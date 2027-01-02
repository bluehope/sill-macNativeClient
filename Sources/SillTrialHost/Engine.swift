import AppKit
import SillHostCore
import StreamProtocol

// A new coordinator gets a fresh process for each start, so each start is a clean one.
// This lets shutdownForExit restore displays and keys before another run.
@MainActor final class Engine: NSObject, NSApplicationDelegate {
    private let channel = Channel(FileHandle(fileDescriptor: STDIN_FILENO, closeOnDealloc: false))
    private var host: StreamCoordinator?
    private let filePanels = FilePanels()
    private var activity: NSObjectProtocol?
    private var offer: RemoteAccess.PairingOffer?
    private var wantsCode = false
    private var last: Snapshot?
    private var ticker: Timer?
    private var warning = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        HostShutdown.install { [weak self] in self?.host }
        channel.listen(Action.self) { [weak self] action in self?.handle(action ?? .stop) }
        Task { await start() }
    }

    private func start() async {
        var config = HostConfig.standard
        config.remoteAccess = true
        config.remotePort = Trial.port
        config.internetAccess = false
        config.requirePairing = true
        config.virtualDesktop = true
        // Tailscale counts as away from home, where Sill streams at a pixel a point. Here both ends are a desk's Macs: as at home.
        (config.awayBitrate, config.awayCaptureScale) = (config.bitrate, config.captureScale)
        config.sendAudio = true
        config.shareFiles = true
        config.shortcutsByDevices = false
        let settings = TrialSettings(config)
        config = settings.now
        guard let store = try? FileIdentityStore(directory: Trial.identityFolder) else {
            channel.send(Snapshot(message: "Host 초기화 실패", warning: "페어링 정보를 저장할 폴더를 열 수 없습니다."))
            return
        }
        let remote = RemoteAccess(store: store)
        remote.logsPairingWindows = false
        remote.userWindowsOpenRemoteDoor = true
        remote.onPairingOffer = { [weak self] value in
            guard let self, self.wantsCode, !value.byDevice else { return }
            self.offer = value
        }
        do {
            // As the command-line host: nothing of Sill.app's folders, locks or updates. The parent strips inherited SILL_* flags.
            let c = try StreamCoordinator(config: config, appKitLoop: true, remote: remote,
                                          homePairing: true, testHooks: true)
            host = c
            c.keepRunningOnListenerFailure()
            c.setMacName(Trial.macName)
            c.onDeviceSettingsChange = { change, _ in settings.take(change) }
            DeviceKeyGuard.start()
            // A device's Get Files: Sill.app's own panel, in the picture it is shown (FilePanels, linked from Sill.app's sources).
            c.onFilesPick = { [filePanels, weak c] id, name, transfer, view in
                filePanels.pick(device: id, name: name, transfer: transfer, view: view, coordinator: c)
            }
            c.onFilesPickClosed = { [filePanels] id, transfer in filePanels.close(device: id, transfer: transfer) }
            c.onFilesPickMoved = { [filePanels] id, transfer, display in filePanels.follow(device: id, transfer: transfer, display: display) }
            await c.start(preselect: nil, promptForPermissions: false)
            publish()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.publish() }
            }
            timer.tolerance = 0.15
            ticker = timer
            RunLoop.main.add(timer, forMode: .common)
        } catch {
            channel.send(Snapshot(message: "Host 초기화 실패", warning: "중지 후 다시 시작해 주세요."))
        }
    }

    private func handle(_ action: Action) {
        warning = ""
        switch action {
        case .stop:
            HostShutdown.releaseForQuit(coordinator: host)
            exit(0)
        case .pair:
            guard last?.ready == true else { return }
            offer = nil
            wantsCode = true
            host?.remote?.openPairing(requestedBy: nil)
        case .cancel:
            wantsCode = false
            offer = nil
            host?.remote?.cancelPairing()
        case .remove(let id):
            if host?.remote?.remove(fingerprint: id) != nil { warning = "페어링을 해제할 수 없습니다." }
        case .screen:
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case .clipboard:
            // Listed in System Settings only once macOS has asked about this app.
            if MacClipboard.access() == .notAsked { MacClipboard.askOnce { } }
        case .accessibility:
            if !AXIsProcessTrusted() {
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            } else if !CGPreflightPostEventAccess() {
                _ = CGRequestPostEventAccess()
            }
        }
        publish()
    }

    private func publish() {
        guard let state = host?.status.snapshot else { return }
        var info = Snapshot()
        info.screen = CGPreflightScreenCaptureAccess()
        // Query the process that posts the input. Never prompt from the status timer.
        info.input = AXIsProcessTrusted()
        info.canPost = CGPreflightPostEventAccess()
        info.clipboard = MacClipboard.access() == .allowed
        info.warning = warning
        let remote = state.remote
        switch remote?.listener {
        case .listening(Trial.port):
            info.ready = true
            info.message = state.devices.isEmpty ? "연결 대기 중" : "기기 연결됨"
        case .portInUse: info.portBusy = true
        case .failed: info.message = "네트워크 연결 실패"
        default: info.message = remote?.identityProblem == nil ? "연결 준비 중" : "Host 인증 준비 실패"
        }
        if let addresses = remote?.addresses {
            info.address = (addresses.first { $0.via == "Tailscale" } ?? addresses.first { $0.kind == "vpn" }
                            ?? addresses.first { $0.kind == "lan" })?.host ?? remote?.lanAddress ?? ""
        }
        if info.address.isEmpty { info.address = ProcessInfo.processInfo.hostName }
        if let stream = state.stream, !state.devices.isEmpty {
            info.picture = "\(stream.width) × \(stream.height)  ·  \(state.encodedFPS) fps"
        }
        for device in state.devices {
            var metrics = [String]()
            if let fps = device.fps, fps >= 0 { metrics.append("\(fps) fps") }
            if let ms = device.rttMs, ms >= 0 { metrics.append("RTT \(ms) ms") }
            if let route = device.remoteRoute { metrics.append(route) }
            let paired = remote?.paired.first { $0.id == device.pairedID }
            if let paired, info.peers.contains(where: { $0.id == paired.id }) { continue }
            info.peers.append(Peer(id: paired?.id ?? String(describing: device.id),
                                   name: paired?.name ?? device.name ?? device.model ?? "연결 기기",
                                   detail: metrics.isEmpty ? "연결됨" : metrics.joined(separator: "  ·  "),
                                   online: true, removable: paired != nil))
        }
        for peer in remote?.paired ?? [] where !info.peers.contains(where: { $0.id == peer.id }) {
            info.peers.append(Peer(id: peer.id, name: peer.name, detail: "페어링됨", online: false, removable: true))
        }
        if case .open(_, let expiry, _, _, let byDevice) = remote?.pairing,
           !byDevice, wantsCode, info.ready, let offer, offer.expiresAt == expiry, expiry > Date() {
            info.pin = offer.groupedCode
            info.deadline = expiry
        } else if offer != nil {
            offer = nil
            wantsCode = false
        }
        if info.online > 0, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "\(Trial.name) streaming")
        } else if info.online == 0, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        if info != last { channel.send(info); last = info }
    }
    func applicationWillTerminate(_ note: Notification) { HostShutdown.releaseForQuit(coordinator: host) }
}
