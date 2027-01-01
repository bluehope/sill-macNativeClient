import AppKit
import Darwin

@MainActor final class StudioModel: ObservableObject {
    @Published var state = Snapshot(message: "중지됨")
    @Published var running = false
    @Published var stopping = false
    @Published var conflict = false
    @Published var busy = false
    @Published var confirmation: Decision?
    var updated: (() -> Void)?
    private var worker: Process?
    private var channel: Channel?
    private var quitting = false
    private var pinRequested = false

    enum Decision {
        case stop, quit, forget(Peer)
        var message: String {
            switch self {
            case .stop, .quit: return "접속이 끊기고 이번 실행의 페어링이 해제됩니다."
            case .forget(let peer): return "\(peer.name) 기기의 접속과 페어링을 해제할까요?"
            }
        }
        var label: String {
            switch self {
            case .stop: return "Host 중지"
            case .quit: return "종료"
            case .forget: return "기기 해제"
            }
        }
    }

    func start() {
        guard worker == nil, !busy, !quitting else { return }
        busy = true
        conflict = false
        state = Snapshot(message: "포트 확인 중")
        updated?()
        Task {
            let free = await Task.detached(priority: .utility) {
                let probe = Process()
                probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
                probe.arguments = ["-nP", "-t", "-iTCP:7547", "-sTCP:LISTEN"]
                probe.standardOutput = FileHandle.nullDevice
                probe.standardError = FileHandle.nullDevice
                do { try probe.run(); probe.waitUntilExit(); return probe.terminationStatus == 1 }
                catch { return false }
            }.value
            busy = false
            guard !quitting else { return }
            guard free else {
                conflict = true
                state = Snapshot(message: "7547 포트 사용 중")
                updated?()
                return
            }
            do { try launch() }
            catch {
                state = Snapshot(message: "시작 실패", warning: "앱을 다시 열어 주세요.")
                updated?()
            }
        }
    }

    private func launch() throws {
        var sockets = [Int32](repeating: -1, count: 2)
        guard let url = Bundle.main.executableURL, socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let local = Channel(FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true))
        let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        defer { try? child.close() }
        _ = fcntl(sockets[0], F_SETFD, FD_CLOEXEC)
        let process = Process()
        process.executableURL = url
        process.arguments = ["--studio-engine"]
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("SILL_") }
        for key in ["DISCOVERY_PORT", "DISCOVERY_BUILD"] { env["SILL_" + key] = "7547" }
        for key in ["MAC_VIDEO_LAB", "MAC_SURFACES", "WATCH_WINDOW_SIZE"] { env["SILL_" + key] = "1" }
        for key in ["FAST_DRAIN", "FINAL_KEY", "ENABLE_FILES", "ENABLE_LIVE_DRAG"] { env["SILL_" + key] = "0" }
        process.environment = env
        process.standardInput = child
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.ended(proc) }
        }
        try process.run()
        worker = process
        channel = local
        running = true
        state = Snapshot()
        updated?()
        local.listen(Snapshot.self) { [weak self] info in
            guard let self, self.worker === process, !self.stopping else { return }
            guard var info else { self.channel?.close(); self.state.pin = ""; return }
            if info.portBusy {
                self.conflict = true
                self.stop()
                return
            }
            if !self.pinRequested { info.pin = "" }
            self.state = info
            self.updated?()
        }
    }

    func send(_ action: Action) {
        switch action {
        case .pair: pinRequested = true
        case .cancel: pinRequested = false; state.pin = ""
        default: break
        }
        channel?.send(action)
    }
    func ask(_ decision: Decision) {
        if !state.peers.isEmpty { confirmation = decision } else { perform(decision) }
    }
    func perform(_ decision: Decision) {
        confirmation = nil
        switch decision {
        case .forget(let peer): send(.remove(peer.id))
        case .stop: stop()
        case .quit: NSApp.terminate(nil)
        }
    }
    func terminate() -> NSApplication.TerminateReply {
        quitting = true
        guard worker != nil else { return .terminateNow }
        stop()
        return .terminateLater
    }
    private func stop() {
        guard let worker, !stopping else { return }
        stopping = true
        state = Snapshot(message: "연결 정리 중")
        updated?()
        send(.stop)
        DispatchQueue.main.asyncAfter(deadline: .now()+5) { [weak self] in
            guard self?.worker === worker, worker.isRunning else { return }
            worker.terminate()
        }
    }
    private func ended(_ process: Process) {
        guard worker === process else { return }
        channel?.close()
        channel = nil
        worker = nil
        pinRequested = false
        confirmation = nil
        running = false
        state = Snapshot(message: conflict ? "7547 포트 사용 중" : (stopping ? "중지됨" : "Host 실행 종료"))
        stopping = false
        updated?()
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
}
