import Foundation
import CryptoKit
import Network
import StreamProtocol

/// A new object owns each user-initiated session. Network callbacks and the compressed
/// video sink run on one serial queue. Only low-rate status changes cross to AppKit.
package final class ViewerSession {
    package enum Event {
        case connecting, paired, retrying(Int), ready(WindowList), ended(String)
        case settings(HostSettingsState)
        case color(StudioColor?)
        case detail(StreamSource, TextPatch?)
        case desktopNotice(String)
        case dragFile(MacDrag)
        case windowVideo(UInt32, Int, Int)
        case video(width: Int, height: Int, received: Int, mbps: Double)
    }

    package enum Service {
        case decoderFallback(StudioColor?)
        case applications([AppInfo])
        case displayColor(MacSurface, StudioColor?)
        case surface(MacSurface, CGSize?), workspace(String), menu(MacMenu), clipboard(String), clipboardImage(Data)
    }
    private var services: ((Service) -> Void)?
    private var surfaces = [MacSurface]()
    private var displays = [UInt32: VideoSink]()
    private var surfaceSizes = [UInt64: CGSize]()
    private var backgroundResizes = [UInt32: UUID]()
    private var repairAfter: [UInt64: Double] = [:]
    private var sentSurfaces: [MacSurface] = []
    private let sound = MacSound()

    package func attachDisplay(_ sink: VideoSink?, slot: UInt32) {
        queue.async {
            self.displays[slot]?.endPresentation()
            self.displays[slot] = sink
        }
    }

    package func requestSurfaces(_ specs: [MacSurface]) {
        queue.async {
            guard MacSurface.valid(specs) else { return }
            self.surfaces = specs
            self.syncSurfaces()
        }
    }

    private func syncSurfaces() {
        guard serviceReady, list?.macSurfaces == true else { return }
        let wanted = surfaces.filter { spec in
            guard let id = spec.window else {
                return Int(spec.slot ?? 0) <= MacSurface.supportedSlots(list?.macSurfaceSlots)
            }
            return list?.active != .window(id) && requested != .window(id) && windows[id] != nil
        }
        guard sentSurfaces != wanted else { return }
        for spec in sentSurfaces where !wanted.contains(spec) {
            surfaceSizes[spec.key] = nil
            repairAfter[spec.key] = nil
            if let id = spec.window { backgroundResizes[id] = nil }
        }
        sentSurfaces = wanted
        send(.macSurfaces, Wire.encode(wanted))
    }

    // Refresh only a settled, still visible background window. Reuse the existing
    // unsubscribe/subscribe pair so a resize needs no new protocol fields.
    private func followBackgroundSizes(_ incoming: WindowList) {
        for spec in sentSurfaces where spec.visible {
            guard let id = spec.window, let before = list?.windows.first(where: { $0.id == id }),
                  let after = incoming.windows.first(where: { $0.id == id }),
                  before.width != after.width || before.height != after.height else { continue }
            let token = UUID()
            backgroundResizes[id] = token
            queue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
                guard let self, self.backgroundResizes[id] == token else { return }
                self.backgroundResizes[id] = nil
                guard self.serviceReady, self.list?.macSurfaces == true, self.sentSurfaces.contains(spec),
                      self.list?.windows.contains(where: { $0.id == id }) == true,
                      self.requested != .window(id), self.list?.active != .window(id) else { return }
                self.sentSurfaces.removeAll { $0.key == spec.key }
                self.surfaceSizes[spec.key] = nil
                self.send(.macSurfaces, Wire.encode(self.sentSurfaces))
                self.syncSurfaces()
            }
        }
    }

    private func extraFrame(_ data: Data, key: Bool) {
        guard serviceReady, let packet = SurfacePacket(data),
              let spec = sentSurfaces.first(where: { $0.key == packet.key && $0.visible }) else { return }
        let sink: VideoSink?
        if let slot = spec.slot { sink = displays[slot] }
        else if let id = spec.window, list?.active != .window(id), requested != .window(id) { sink = windows[id] }
        else { return }
        guard let sink else { return }
        func requestRepair() {
            guard now >= (repairAfter[spec.key] ?? 0) else { return }
            repairAfter[spec.key] = now + 0.5
            send(.macSurfaces, Wire.encode(spec))
        }
        if key {
            let firstPicture = !sink.hasSubmittedFrame
            let expected = spec.slot == nil ? nil : CGSize(width: spec.width, height: spec.height)
            guard !packet.config.isEmpty, let size = sink.configure(packet.config, expected: expected),
                  sink.submit(packet.frame, key: true) else {
                surfaceSizes[spec.key] = nil
                requestRepair()
                return
            }
            // A profile may change while the geometry is identical. Read the SPS
            // only after the renderer accepted this display's independent frame.
            if spec.slot != nil {
                let received = ParameterSets(encoded: packet.config).flatMap(StudioColor.inspect)
                services?(.displayColor(spec, received))
            }
            if firstPicture || surfaceSizes[spec.key] != size {
                surfaceSizes[spec.key] = size
                services?(.surface(spec, size))
            }
        } else if surfaceSizes[spec.key] == nil || !sink.submit(packet.frame, key: false) {
            requestRepair()
        }
    }

    static func supportsInput(_ event: InputEvent, list: WindowList) -> Bool {
        switch event {
        case .pointer(let action, _, _) where action.auxiliary != nil: return list.macAuxiliaryMouse == true
        case .magnify, .rotate: return (list.pinch ?? 0) >= Pinch.generation
        default: return true
        }
    }

    package func surfaceInput(_ event: InputEvent, slot: UInt32) {
        queue.async {
            guard self.serviceReady, let list = self.list, list.macSurfaces == true,
                  Self.supportsInput(event, list: list),
                  self.displays[slot]?.hasSubmittedFrame == true,
                  self.sentSurfaces.contains(where: { $0.slot == slot && $0.visible }) else { return }
            self.send(.macSurfaceInput, Wire.encode(SurfaceInput(slot: slot, event: event)))
        }
    }

    private func closeSurfaces() {
        surfaces = []
        sentSurfaces = []
        surfaceSizes.removeAll()
        repairAfter.removeAll()
        backgroundResizes.removeAll()
        displays.values.forEach { $0.endPresentation() }
        displays.removeAll()
    }
    private var playSound = false
    private var receivesImages = false
    private var receivesText = false
    private lazy var filePipe = NativeFiles(emit: { [weak self] kind, bytes in
        guard let self, self.serviceReady else { return }
        self.send(kind, bytes)
    }, feedback: { [weak self] message in self?.notify(.desktopNotice(message)) })

    package func fetchDrag(_ offer: MacDrag, to url: URL, done: @escaping (Error?) -> Void) {
        queue.async {
            guard self.serviceReady, self.list?.macFileDrag == true, self.list?.active == offer.source else {
                return done(CocoaError(.userCancelled))
            }
            self.filePipe.fetch(offer,to:url,done:done)
        }
    }
    package func liveDrop(_ step: MacDrag, files: [URL] = []) {
        queue.async {
            guard self.serviceReady, self.list?.macFileDrag == true, step.source == self.list?.active,
                  !self.waitingForSource, step.isPosition else { return }
            if step.operation == "begin" {
                self.filePipe.offer(files,at:nil,drag:step)
            } else { self.send(.macFileDrag,Wire.encode(step)) }
        }
    }
    package func pickFiles(into folder: URL) {
        queue.async {
            guard self.serviceReady, (self.list?.files ?? 0) >= FilePolicy.gives else { return }
            self.filePipe.request(into: folder)
        }
    }
    package func drop(_ urls: [URL], point: CGPoint?, source: StreamSource) {
        queue.async {
            guard self.serviceReady, self.list?.active == source, !self.waitingForSource,
                  (self.list?.files ?? 0) >= FilePolicy.takes else {
                self.notify(.desktopNotice("현재 화면에서 파일 전송을 사용할 수 없습니다."))
                return
            }
            self.filePipe.offer(urls, at: point)
        }
    }
    private var menuRequested = false
    private var installed: [AppInfo] = []
    private var published: [AppInfo] = []
    private var allowLaunch = false

    private func publishApps() {
        let available = serviceReady ? installed : []
        guard available != published else { return }
        published = available
        services?(.applications(available))
    }

    private func clearApps() {
        installed.removeAll()
        allowLaunch = false
        publishApps()
    }

    package func enableAppLaunch(_ enabled: Bool) {
        queue.async { self.allowLaunch = enabled && self.serviceReady }
    }

    package func launchApplication(_ id: String) {
        queue.async {
            guard self.allowLaunch, self.serviceReady, !id.isEmpty,
                  self.installed.contains(where: { $0.bundleID == id }) else { return }
            self.send(.launchApp, Wire.encode(LaunchApp(bundleID: id)))
        }
    }
    private var serviceReady: Bool {
        guard let list else { return false }
        return list.locked != true && list.offConsole != true && settings?.sessionPaired == true
    }

    package func configureServices(sound: Bool, receive: @escaping (Service) -> Void) {
        queue.async { self.services = receive; self.playSound = sound }
    }

    package func muteSound() {
        queue.async { self.playSound = false; self.sound.stop() }
    }

    package func clipboard(_ text: String? = nil, receive: Bool = false, images: Bool = false) {
        queue.async {
            guard self.serviceReady, (self.list?.clipboard ?? 0) >= 1 else { return }
            if let text {
                guard let payload = ClipboardPolicy.payload(text: text) else { return }
                self.send(.clipboard, payload)
                // A paste is also a subscription on this protocol.
                if !self.receivesText && !self.receivesImages {
                    self.send(.clipboard, Wire.encode(Clipboard(stop: true)))
                }
            } else {
                self.receivesText = receive
                self.receivesImages = images && (self.list?.clipboard ?? 0) >= ClipboardPolicy.imageGeneration
                self.sendClipboardChoice()
            }
        }
    }

    private func sendClipboardChoice() {
        send(.clipboard, receivesText || receivesImages ? ClipboardPolicy.subscription(images: receivesImages)
             : Wire.encode(Clipboard(stop: true)))
    }

    package func clipboardImage(_ image: Data) {
        queue.async {
            guard self.serviceReady, self.receivesImages, (self.list?.clipboard ?? 0) >= ClipboardPolicy.imageGeneration,
                  let payload = ClipboardPolicy.payload(image: image), payload.count <= StreamMessage.maxClientPayload else { return }
            self.send(.clipboard, payload)
        }
    }

    package func menu(_ request: FetchMenu, press: Bool) {
        queue.async {
            guard self.serviceReady, !self.waitingForSource, self.list?.active == self.requested else { return }
            if request.id == nil { self.menuRequested = true }
            guard self.menuRequested else { return }
            if press {
                guard let version = request.version, let id = request.id, let title = request.title else { return }
                self.send(.pressMenuItem, Wire.encode(PressMenuItem(version: version, id: id, title: title, token: request.token)))
            } else {
                self.send(.fetchMenu, Wire.encode(request))
            }
        }
    }

    private let queue = DispatchQueue(label: "sill.viewer.stream", qos: .userInteractive)
    private let address: Destination
    private let store: PairingStore
    private let sink: VideoSink
    private var windows: [UInt32: VideoSink] = [:]
    private var configured: StreamSource = .none
    private var nextPick = 0.0
    private var retriesLeft = 0

    // A virtual desktop stays the same stop when physical displays are added.
    // Single-display hosts omit the index. No display name or size is an ID.
    private static func changedDesktop(from previous: WindowList?, to next: WindowList) -> Bool {
        guard let previous, previous.active == .desktop, next.active == .desktop else { return false }
        let wasVirtual = previous.desktopVirtual != nil && previous.desktopVirtual == previous.desktopDisplay
        let isVirtual = next.desktopVirtual != nil && next.desktopVirtual == next.desktopDisplay
        if wasVirtual || isVirtual { return wasVirtual != isVirtual }
        return (previous.desktopDisplay ?? 1) != (next.desktopDisplay ?? 1)
    }

    private var activeSink: VideoSink? {
        switch configured {
        case .desktop: return sink
        case .window(let id): return windows[id]
        case .none: return nil
        }
    }

    private func closeWindowSinks() {
        // The measurement window shares the desktop sink, which is retired separately.
        for video in windows.values where video !== sink { video.endPresentation() }
        windows.removeAll()
    }

    package func attach(_ video: VideoSink?, to id: UInt32) {
        queue.async {
            self.windows[id]?.endPresentation()
            self.windows[id] = video
            if self.configured == .window(id) {
                self.configured = .none
                if video != nil { self.requestKeyframe() }
            }
        }
    }
    private let notify: (Event) -> Void
    private var identity: RemoteIdentity?
    private var pin: Data?
    // Network.framework may surface a rejected peer as a transport error. A
    // failed pin must never be converted into a retry. Access on queue only.
    private final class PeerCheck {
        let expected: Data?
        var refused = false
        init(_ expected: Data?) { self.expected = expected }
        func accept(_ peer: Data?) -> Bool {
            if peer == nil || (expected != nil && expected != peer) { refused = true }
            return !refused
        }
    }
    private var peerCheck: PeerCheck?
    private var connection: NWConnection?
    private var loginObserver: LoginObserver?

    /// The caller owns the non-activating panel. End observation at the first
    /// source, console, pairing or transport boundary. Never resume implicitly.
    package func observeLogin(_ update: (@MainActor (LoginObserver.Phase, LoginTiming) -> Void)?) {
        queue.async {
            self.loginObserver = update.map(LoginObserver.init)
            self.updateLoginObservation()
        }
    }

    private func updateLoginObservation() {
        guard let loginObserver else { return }
        guard !stopped, let list, list.active == .desktop, list.offConsole != true,
              settings?.sessionPaired == true else {
            loginObserver.invalidate()
            self.loginObserver = nil
            return
        }
        loginObserver.state(locked: list.locked == true, at: now)
    }

    private var monitor: DiagnosticMonitor?
    private var recording: DiagnosticMonitor? {
        guard let monitor, serviceReady else { return nil }
        return monitor
    }
    private var diagnosticClock: DispatchSourceTimer?
    private var receivedColor: StudioColor?

    /// Called when the local diagnostic window opens or closes. Samples never
    /// affect the feedback loop or select a different transport policy.
    package func diagnose(_ reply: (@MainActor (StreamDiagnostics?) -> Void)?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.diagnosticClock?.cancel()
            self.diagnosticClock = nil
            self.monitor = nil
            guard let reply, !self.stopped else { return }
            self.monitor = DiagnosticMonitor()
            let clock = DispatchSource.makeTimerSource(queue: self.queue)
            self.diagnosticClock = clock
            var nextUpdate = 0.0
            clock.schedule(deadline: .now(), repeating: .milliseconds(100))
            clock.setEventHandler { [weak self] in
                guard let self, let monitor = self.monitor else { return }
                let ready = self.serviceReady && self.configured != .none &&
                    self.list?.active == self.configured && !self.waitingForSource
                if ready, let sink = self.activeSink, !monitor.sampling {
                    monitor.sampling = true
                    sink.metrics { [weak self, weak monitor, weak sink] sample in
                        guard let self, let monitor else { return }
                        self.queue.async {
                            monitor.sampling = false
                            guard self.monitor === monitor, self.activeSink === sink, self.serviceReady else { return }
                            monitor.observe(sample, at: self.now)
                        }
                    }
                }
                guard self.now >= nextUpdate else { return }
                nextUpdate = self.now + 0.5
                var result = monitor.snapshot(at: self.now, supported: self.supportsQueue)
                if self.configured == .desktop, let requested = self.viewport {
                    result.requestedWidth = Int(exactly: requested.width * 2)
                    result.requestedHeight = Int(exactly: requested.height * 2)
                }
                result.width = self.width
                result.height = self.height
                result.color = self.receivedColor
                if self.canReportQuality { result.renderer = self.observations }
                if self.list?.macVideoLab == self.labVersion { result.requestedColor = self.negotiated }
                let report = ready ? result : nil
                DispatchQueue.main.async { reply(report) }
            }
            clock.resume()
        }
    }

    private var supportsQueue: Bool {
        list?.macProgress == true && list?.macQueueStatus == true && serviceReady
    }

    private var recovery = MediaRecovery()
    private var waitingForReference = false
    private var mediaReconnectAfter = -Double.infinity
    private var heartbeat: DispatchSourceTimer?
    private var list: WindowList?
    private var settings: HostSettingsState?
    private var stopped = false
    private var retries = 0
    private var lastReply = 0.0
    private var intervalStart = 0.0
    private var frames = 0
    private var bytes = 0
    private var viewport: Viewport?
    private var initialDesktop: Int?
    private var pressure = LinkPressure()
    private var motion = false
    private var desired = StudioColor.c420
    private var unsupported: StudioColor? {
        didSet { if unsupported != oldValue { services?(.decoderFallback(unsupported)) } }
    }
    private var negotiated: StudioColor { unsupported == nil ? desired : .c420 }

    // The Host shares its color setting with visible surfaces. Consume errors
    // on the existing heartbeat, even if the picture has stopped advancing.
    private func checkDecoder() {
        guard serviceReady, list?.macVideoLab == labVersion, desired != .c420,
              unsupported == nil, !waitingForSource, viewport != nil else { return }
        let visible = sentSurfaces.lazy.filter(\.visible).compactMap { [self] spec in
            spec.slot.flatMap { displays[$0] } ?? spec.window.flatMap { windows[$0] }
        }
        guard activeSink?.takeUnsupportedColor() == desired ||
                visible.contains(where: { $0.takeUnsupportedColor() == desired }) else { return }
        unsupported = desired
        clearDetail()
        sendViewport()
    }
    package var measureFrames = false
    package var syntheticDocument = false
    private var labVersion: Int { measureFrames && syntheticDocument ? 2 : 1 }
    private var readDelay = 0
    private var admissionDelay = 0
    package func benchMode(_ mode: StudioColor, text: Bool, ack: Bool, delay: Int) {
        queue.async {
            guard self.measureFrames, self.list?.macVideoLab == self.labVersion else { return }
            self.clearDetail()
            self.unsupported = nil
            self.desired = mode
            self.text = text
            if self.controlsFrames != ack { self.resetQuality() }
            self.controlsFrames = ack
            self.readDelay = max(0, min(50, delay))
            self.admissionDelay = -max(-50, min(0, delay))
            self.sendViewport()
            self.send(.keyframeRequest)
        }
    }
    #if DEBUG
    // Counts only, never text, window names or pixel content. Install before start.
    var inspectFeedback: ((StreamMessageKind, Int) -> Void)?
    func evictTestRegion() {
        queue.async { self.cache = TextRegionCache() }
    }
    #endif
    private var cache = TextRegionCache()
    private var reuse = false
    private var quality = false
    private var observations = RendererObservations()
    private var counters: RenderCounters?
    private var probe: UUID?
    package func feedback(qoe: Bool, cache: Bool) {
        queue.async {
            if self.quality != qoe {
                self.quality = qoe
                self.resetQuality()
            }
            if self.reuse != cache {
                self.reuse = cache
                self.cache = TextRegionCache()
                self.sendViewport()
            }
        }
    }
    private func resetFeedback() {
        cache = TextRegionCache()
        resetQuality()
    }

    private func resetQuality() {
        counters = nil
        probe = nil
        observations = RendererObservations()
    }

    private var canReportQuality: Bool {
        quality && controlsFrames && serviceReady && !waitingForSource && configured != .none
            && configured == list?.active && requested == configured
            && list?.acceptsMacRequest(.macQoE, version: labVersion) == true
    }

    private func reportQuality() {
        guard canReportQuality, probe == nil,
              let sink = activeSink, let connection else { return }
        let token = UUID()
        probe = token
        sink.metrics { [weak self, weak connection, weak sink] sample in
            guard let owner = self else { return }
            owner.queue.async { [weak connection, weak sink] in
                guard owner.probe == token else { return }
                owner.probe = nil
                guard let connection, let sink, owner.connection === connection,
                      owner.activeSink === sink, owner.canReportQuality, let sample else {
                    owner.counters = nil
                    return
                }
                defer { owner.counters = sample }
                guard let previous = owner.counters, let report = RenderReport(previous: previous, current: sample) else { return }
                let data = Wire.encode(report)
                owner.send(.macQoE, data)
                owner.observations.record(report, bytes: StreamMessage.headerLength + data.count)
                #if DEBUG
                owner.inspectFeedback?(.macQoE, report.frames)
                #endif
            }
        }
    }

    private var controlsFrames = false
    package func frameControl(_ on: Bool) {
        queue.async {
            if self.controlsFrames != on { self.resetQuality() }
            self.controlsFrames = on
            self.sendViewport()
        }
    }
    private var text = false
    private var lastVideoToken: Double?
    private var patched: StreamSource?

    private func clearDetail() {
        lastVideoToken = nil
        if let patched { notify(.detail(patched, nil)); self.patched = nil }
    }

    package func progressive(_ on: Bool) {
        queue.async {
            self.text = on
            if !on { self.clearDetail() }
            self.sendViewport()
            if on { self.send(.keyframeRequest) }
        }
    }

    package func color(_ color: StudioColor) {
        queue.async {
            self.clearDetail()
            self.unsupported = nil
            self.desired = color
            self.sendViewport()
        }
    }
    private static let heartbeatPeriod: TimeInterval = 0.25
    private var lastProgressQuery = -Double.infinity
    private var lastTick = 0.0

    package func setMotion(_ enabled: Bool) {
        queue.async {
            self.motion = enabled
            self.sendViewport()
        }
    }

    private func sendViewport(refresh: Bool = false) {
        guard let list, var view = viewport else { return }
        if refresh, list.macVideoLab == labVersion { view.macRefreshCapture = true }
        if list.macVideoLab == labVersion {
            view.macHEVC = negotiated.rawValue
            view.macText = text && negotiated == .c444
            view.macFrameAck = controlsFrames
        }
        if list.macFeedback == true { view.macCache = reuse && view.macText == true }
        if list.macStreamPriority == true {
            view.preferMotion = motion
            view.congestionLevel = pressure.level
        }
        send(.viewport, Wire.encode(view))
    }

    package func resizeWindow(_ id: UInt32, points: CGSize) {
        queue.async {
            guard let list = self.list, list.macWindowResize == true, list.locked != true,
                  list.offConsole != true, self.settings?.sessionPaired == true,
                  list.active == .window(id), self.requested == list.active, !self.waitingForSource,
                  (120...8192).contains(points.width), (80...8192).contains(points.height) else { return }
            var command = WindowCommand(id: id, action: .resize)
            command.widthPt = Int(points.width.rounded())
            command.heightPt = Int(points.height.rounded())
            guard command.resizeTarget != nil else { return }
            self.send(.windowCommand, Wire.encode(command))
        }
    }
    private var requested: StreamSource = .desktop
    private var waitingForSource = false
    private var skippedSourceKey = false
    private var pendingDesktop: UUID?
    private var width = 0
    private var height = 0
    // The Host limits all keyframe messages, including explicit mode changes.
    private var lastKeyMessage = -Double.infinity
    private var lastRequest = -Double.infinity
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    package init(address: Destination, store: PairingStore, sink: VideoSink,
                 initialFit: Viewport? = nil, notify: @escaping (Event) -> Void) {
        // The first window list sends this viewport before selecting the desktop.
        // The host owns availability, locking and the decision to join a live stream.
        if let initialFit, ViewportBounds.refusal(initialFit) == nil {
            viewport = initialFit
            initialDesktop = DesktopDisplays.startOutright
        }
        self.address = address
        self.store = store
        self.sink = sink
        self.notify = notify
    }

    private var allowDirect = false
    package func start(code: String, link: PairLink? = nil, allowDirect: Bool = false) {
        queue.async {
            guard !self.stopped, self.identity == nil else { return }
            do {
                self.allowDirect = allowDirect
                if let link {
                    guard code.isEmpty, link.addresses.contains(where: {
                        $0.host == self.address.host && ($0.port ?? link.port) == Int(self.address.port)
                    }), let key = RemoteKey.generate(), let identity = RemoteIdentity(privateKey: key)
                    else { return self.end("Select an address listed in the pairing link.") }
                    self.identity = identity
                    self.open(code: nil, link: link)
                } else if code.isEmpty {
                    guard let saved = try self.store.read(self.address) else {
                        return self.end("Pair with the 12-digit code shown on this Mac’s host.")
                    }
                    guard saved.hostPin.count == 32,
                          let key = RemoteKey.importPrivate(saved.deviceKey),
                          let identity = RemoteIdentity(privateKey: key) else {
                        return self.end("This pairing cannot be opened. Pair again.")
                    }
                    self.identity = identity
                    self.pin = saved.hostPin
                    self.open(code: nil)
                } else {
                    guard case .success(let digits) = PairingCode.check(code) else {
                        return self.end("Check the 12-digit pairing code.")
                    }
                    guard let key = RemoteKey.generate(), let identity = RemoteIdentity(privateKey: key)
                    else { return self.end("Could not create a device identity.") }
                    self.identity = identity
                    self.open(code: digits)
                }
            } catch { self.end("Unable to read the pairing from Keychain.") }
        }
    }

    package func stop() { queue.async { self.end("Disconnected") } }

    private func closeTransport() {
        loginObserver?.invalidate()
        loginObserver = nil
        receivedColor = nil
        unsupported = nil
        if monitor != nil { monitor = DiagnosticMonitor() }
        if stopped {
            diagnosticClock?.cancel()
            diagnosticClock = nil
            monitor = nil
        }
        filePipe.reset()
        resetFeedback()
        closeSurfaces()
        clearApps()
        sound.stop()
        receivesImages = false
        receivesText = false
        menuRequested = false
        clearDetail()
        recovery = MediaRecovery()
        waitingForReference = false
        heartbeat?.cancel()
        heartbeat = nil
        pressure = LinkPressure()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        pendingDesktop = nil
        list = nil
        closeWindowSinks()
        configured = .none
        requested = .desktop
        retriesLeft = 0
        settings = nil
        waitingForSource = false
        skippedSourceKey = false
        width = 0
        height = 0
        frames = 0
        bytes = 0
        lastKeyMessage = -.infinity
        lastRequest = -.infinity
        lastProgressQuery = -.infinity
        sink.endPresentation()
    }

    private func end(_ reason: String) {
        guard !stopped else { return }
        stopped = true
        closeTransport()
        identity = nil
        notify(.ended(reason))
    }

    private func lost() {
        guard !stopped else { return }
        if peerCheck?.refused == true { return end("Host identity mismatch. Check the host and port.") }
        // A code is single-use. Never retry a pairing or fall back to unpinned transport.
        guard pin != nil, retries < 5 else { return end("Connection closed. Check the host and port.") }
        let reason: StreamDiagnostics.Repair? = recording.map {
            $0.value.recovery == .mediaReconnect ? .mediaReconnect : .transportRetry
        }
        closeTransport()
        monitor?.value.recovery = reason
        let delay = min(8, 1 << retries)
        retries += 1
        notify(.retrying(delay))
        queue.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in self?.open(code: nil) }
    }

    private func open(code: String?, link: PairLink? = nil) {
        guard !stopped, let identity, let port = NWEndpoint.Port(rawValue: address.port) else { return }
        let expected = link?.fingerprint ?? pin
        let protocolName = code == nil && link == nil ? RemoteTLS.sessionALPN : RemoteTLS.pairingALPN
        guard code != nil || expected != nil else { return end("A pairing is required.") }
        let check = PeerCheck(expected)
        peerCheck = check
        let tls = RemoteTLS.options(identity: identity.tls, role: .client(alpn: protocolName),
                                    verify: check.accept, queue: queue)
        let params = RemoteTLS.parameters(tls: tls, dialing: true)
        params.includePeerToPeer = allowDirect
        if address.host == "127.0.0.1" || address.host == "::1" { params.requiredInterfaceType = .loopback }
        let transport = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: params)
        connection = transport
        notify(.connecting)
        transport.stateUpdateHandler = { [weak self, weak transport] state in
            guard let self, let transport, transport === self.connection else { return }
            if check.refused { return self.end("Host identity mismatch. Check the host and port.") }
            switch state {
            case .ready:
                guard RemoteTLS.negotiatedALPN(transport) == protocolName,
                      let peer = RemoteTLS.peerFingerprint(transport) else {
                    return self.end("The host did not negotiate Sill TLS.")
                }
                if let link {
                    guard peer == link.fingerprint else { return self.end("Pairing link host mismatch.") }
                    self.pair(transport, code: nil, peer: peer, identity: identity, link: link)
                } else if let code {
                    self.pair(transport, code: code, peer: peer, identity: identity)
                } else if peer == expected {
                    self.beginSession(transport)
                } else { self.end("Host identity changed. Check the Mac before pairing again.") }
            case .failed(let error):
                if case .tls = error { self.end("TLS verification failed. Check the pairing and host.") }
                else { self.lost() }
            default: break
            }
        }
        transport.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak transport] in
            guard let self, let transport, transport === self.connection, self.list == nil else { return }
            self.lost()
        }
    }

    #if DEBUG
    // An unstarted replay reports kinds only. Never observe real transport or content.
    var inspectReplaySend: ((StreamMessageKind) -> Void)?
    #endif
    private func send(_ kind: StreamMessageKind, _ payload: Data = Data(), timestamp: Double? = nil) {
        if (200...209).contains(kind.rawValue), list?.acceptsMacRequest(kind, version: labVersion) != true { return }
        #if DEBUG
        if connection == nil && identity == nil { inspectReplaySend?(kind) }
        if kind == .keyframeRequest && connection != nil { traceRecovery("request") }
        #endif
        guard let connection else { return }
        if kind == .keyframeRequest { lastKeyMessage = now }
        let data = StreamMessage(kind: kind, timestamp: timestamp ?? Date().timeIntervalSince1970,
                                 isKeyframe: false, payload: payload).serialized()
        connection.send(content: data, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection, connection === self.connection, error != nil else { return }
            self.lost()
        })
    }

    private func read(_ transport: NWConnection, pairing: Bool = false,
                      receive: @escaping (StreamHeader, Data) -> Void) {
        transport.receive(minimumIncompleteLength: StreamMessage.headerLength,
                          maximumLength: StreamMessage.headerLength) { [weak self] data, _, _, _ in
            guard let self, transport === self.connection else { return }
            guard let data, let header = StreamMessage.parseHeader(data) else { return self.lost() }
            let size = header.payloadLength
            guard size <= StreamMessage.maxHostPayload(for: header.kind),
                  !pairing || (header.kind == .pairResult && size <= StreamMessage.maxPairingPayload)
            else { return self.end("Unexpected message from the host.") }
            if size == 0 { return receive(header, Data()) }
            transport.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, _, _ in
                guard let self, transport === self.connection else { return }
                guard let data, data.count == size else { return self.lost() }
                receive(header, data)
            }
        }
    }

    private func pair(_ transport: NWConnection, code: String?, peer: Data, identity: RemoteIdentity, link: PairLink? = nil) {
        let qr = link.map { PairingProof.qrKey(secret: $0.secret) }
        guard let key = qr ?? code.flatMap({ PairingProof.codeKey(code: $0, macFingerprint: peer) }) else {
            return end("Pairing unavailable.")
        }
        let proof = PairingProof.deviceProof(key: key, deviceFingerprint: identity.fingerprint, macFingerprint: peer)
        let request = PairRequest(method: link == nil ? PairRequest.code : PairRequest.qr, proof: Base64URL.encode(proof),
                                  name: "Sill Native Viewer", model: "Mac")
        send(.pairRequest, Wire.encode(request))
        read(transport, pairing: true) { [weak self] _, bytes in
            guard let self else { return }
            guard let result = Wire.decode(PairResult.self, from: bytes), result.ok,
                  let answer = result.proof.flatMap(Base64URL.decode),
                  PairingProof.isValidMacProof(answer, key: key, macFingerprint: peer,
                                              deviceFingerprint: identity.fingerprint),
                  let privateKey = RemoteKey.export(identity.privateKey)
            else { return self.end("Pairing failed. Check the host and request a fresh code.") }
            do {
                try self.store.save(PairingRecord(deviceKey: privateKey, hostPin: peer), for: self.address)
            } catch { return self.end("Could not save the pairing to Keychain.") }
            self.pin = peer
            self.closeTransport()
            self.notify(.paired)
            self.open(code: nil)
        }
    }

    // Each explicit Connect gets a new session. A transport retry must not
    // force the user back to the virtual display after a manual switch.
    func takeHello(version: String?) -> Hello {
        var hello = Hello(appVersion: version, protocol: SillProtocol.current, device: "Mac", name: "Sill Native Viewer")
        hello.desktopStart = initialDesktop
        initialDesktop = nil
        hello.files = FilePolicy.deviceTakes
        hello.macFileDrag = true
        if playSound { hello.audio = AudioCodec.devicePlays }
        return hello
    }

    private func beginSession(_ transport: NWConnection) {
        #if DEBUG
        traceRecovery("session")
        #endif
        lastReply = now
        intervalStart = now
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        if let pin { services?(.workspace(SHA256.hash(data: pin).map { String(format: "%02x", $0) }.joined())) }
        send(.hello, Wire.encode(takeHello(version: version)))
        next(transport)
        let clock = DispatchSource.makeTimerSource(queue: queue)
        heartbeat = clock
        clock.schedule(deadline: .now() + Self.heartbeatPeriod, repeating: Self.heartbeatPeriod)
        clock.setEventHandler { [weak self, weak transport] in
            guard let self, let transport, transport === self.connection, self.list != nil else { return }
            self.tick()
        }
        clock.resume()
    }

    private func tick() {
        if serviceReady { filePipe.tick() } else { filePipe.reset() }
        if now - lastReply > 18 { return lost() }
        checkDecoder()
        if canCheckMedia, repairAllowed, recovery.takeDeferredRequest() {
            repairPicture()
        }
        // Every other 250 ms heartbeat, allowing for timer jitter. The Host
        // accepts queries at least 400 ms apart. Keep the stats cadence separate.
        if canCheckMedia, now - lastProgressQuery >= 0.45 {
            lastProgressQuery = now
            send(.macProgress, monitor != nil && supportsQueue ? MacQueueStatus.query : Data())
        }
        let measure = list?.macStreamPriority == true && list?.active == .desktop
        guard measure || now - lastTick >= 0.95 else { return }
        var stamp = now.bitPattern.bigEndian
        send(.ping, withUnsafeBytes(of: &stamp) { Data($0) })
        guard now - lastTick >= 0.95 else { return }
        lastTick = now
        reportQuality()
        if let list, list.locked != true, list.offConsole != true, waitingForSource, now >= nextPick {
            if retriesLeft > 0 {
                retriesLeft -= 1
                nextPick = now + 1
                send(.selectSource, Wire.encode(requested))
            } else {
                waitingForSource = false
                notify(.desktopNotice("The selected window did not start. Select it again."))
            }
        }
        if let list, !waitingForSource, list.active != .none, activeSink?.needsKeyframe != false {
            if monitor?.value.recovery == nil { recording?.value.recovery = .rendererNeedsKey }
            requestKeyframe()
        }
        let elapsed = max(0.1, now - intervalStart)
        if configured == .desktop { notify(.video(width: width, height: height, received: Int((Double(frames) / elapsed).rounded()),
                      mbps: Double(bytes) * 8e-6 / elapsed)) }
        frames = 0
        bytes = 0
        intervalStart = now
    }

    private var canCheckMedia: Bool {
        guard let list else { return false }
        return list.macProgress == true && list.locked != true && list.offConsole != true
            && list.active != .none && list.active == requested && !waitingForSource
            && (requested == .desktop || activeSink != nil)
    }

    private func progress(_ data: Data) {
        guard canCheckMedia else { return }
        // Still process the progress prefix if the panel closed in flight.
        if data.count != 16 {
            guard supportsQueue, let status = MacQueueStatus(reply: data) else { return }
            recording?.report(status, at: now)
        }
        let epoch = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
        let latest = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self).bigEndian }
        switch recovery.check(generation: epoch, latest: latest, now: now, canRequest: repairAllowed) {
        case .none: break
        case .request: repairPicture()
        case .resume:
            recording?.value.recovery = .reselect
            #if DEBUG
            if testFault != nil { counts.reselections += 1 }
            #endif
            sendViewport()
            send(.selectSource, Wire.encode(requested))
            requestKeyframe()
        case .reconnect:
            guard now >= mediaReconnectAfter else {
                return end("Video could not be restored. Reconnect to this host.")
            }
            recording?.value.recovery = .mediaReconnect
            mediaReconnectAfter = now + 60
            lost()
        }
    }

    // The Host measures its 1 s cooldown at receipt, not at our send time.
    // Allow one heartbeat for delivery jitter. Keep the Viewer limit as well.
    private static let repairSpacing = 1 + heartbeatPeriod
    private var repairAllowed: Bool {
        let time = now
        return time - lastKeyMessage >= Self.repairSpacing && time - lastRequest >= requestInterval
    }

    private func repairPicture() {
        #if DEBUG
        mark("repair")
        #endif
        recording?.value.recovery = .missingProgress
        #if DEBUG
        if testFault != nil { counts.repairRequests += 1 }
        #endif
        // A late patch or cache reference must wait for the new base picture too.
        clearDetail()
        waitingForReference = true
        requestKeyframe()
    }

    private var pacingActive: Bool { controlsFrames && list?.macVideoLab == labVersion }

    private var requestInterval: Double {
        if pacingActive { return 0.35 }
        // A request during startup may itself be lost. Once a reference
        // has been submitted, preserve the steady-state retry budget.
        return activeSink?.hasSubmittedFrame == false ? Self.repairSpacing : 2
    }

    private func requestKeyframe() {
        #if DEBUG
        mark("ask")
        #endif
        let interval = now - lastRequest
        guard interval >= requestInterval else {
            #if DEBUG
            if testFault != nil {
                traceRecovery("limited")
                counts.rateLimited += 1
                counts.limitedInterval = interval
            }
            #endif
            return
        }
        #if DEBUG
        if testFault != nil { counts.requests += 1 }
        #endif
        send(.keyframeRequest)
        lastRequest = now
        #if DEBUG
        mark("sent")
        #endif
    }

    private func next(_ transport: NWConnection) {
        read(transport) { [weak self] header, data in
            guard let self else { return }
            #if DEBUG
            if let fault = self.testFault {
                if header.kind == .pong { self.counts.pongs += 1 }
                if header.kind == .frame {
                    if fault == .silence || (fault == .repair && !header.isKeyframe) {
                        if header.isKeyframe { self.traceRecovery("blockedKey") }
                        self.counts.filtered += 1
                        self.next(transport)
                        return
                    }
                    if header.isKeyframe { self.traceRecovery("key") }
                    else if self.activeSink?.needsKeyframe == true { self.traceRecovery("delta") }
                    if fault == .delay {
                        self.counts.delayed += 1
                        self.queue.asyncAfter(deadline: .now() + .milliseconds(35)) { [weak self] in
                            guard let self, self.connection === transport else { return }
                            self.lastReply = self.now
                            self.consume(header, data, from: transport, until: self.now + 0.040)
                        }
                        return
                    }
                }
            }
            #endif
            self.lastReply = self.now
            if self.measureFrames, header.kind == .frame {
                print("incoming",self.now,header.timestamp,data.count)
            }
            if self.measureFrames, self.admissionDelay > 0, header.kind == .frame {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(self.admissionDelay)) { [weak self] in
                    guard let self else { return }
                    self.consume(header, data, from: transport, until: self.now + 0.040)
                }
            } else {
                self.consume(header, data, from: transport, until: self.now + 0.040)
            }
        }
    }

    /// Hold at most one sample on the ordered transport. A burst after a large
    /// keyframe should not break the entire prediction chain. No main-thread wait.
    private func consume(_ header: StreamHeader, _ data: Data, from transport: NWConnection, until limit: Double) {
        guard connection === transport else { return }
        if header.kind == .frame, !header.isKeyframe, pacingActive,
           activeSink?.temporarilyFull == true, now < limit {
            queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
                self?.consume(header, data, from: transport, until: limit)
            }
            return
        }
        handle(header, data)
        guard connection === transport else { return }
        if readDelay > 0, header.kind == .frame {
            queue.asyncAfter(deadline: .now() + .milliseconds(readDelay)) {
                if self.connection === transport { self.next(transport) }
            }
        } else { next(transport) }
    }

    #if DEBUG
    private var replayAudio = false
    private var replayedPackets = 0
    var injectedDuplicates: Int { queue.sync { replayedPackets } }
    private var traceAV = false
    private var submissions: [(Double, Double)] = []
    var offlinePictures: [(Double, Double)] { queue.sync { submissions } }
    func useOfflineAudio(trace: Bool = false, replay: Bool = false) {
        queue.sync {
            precondition(connection == nil && identity == nil && address.host == "127.0.0.1")
            replayAudio = trace && replay
            traceAV = trace
            sound.enableOffline()
        }
    }
    var offlineAudio: MacSound.OfflineCounts? { queue.sync { sound.offlineCounts } }
    enum MediaFault { case pass, silence, delay, repair }
    struct Counts {
        var frames = 0, filtered = 0, delayed = 0, pongs = 0, requests = 0
        var repairRequests = 0, reselections = 0, rateLimited = 0
        var limitedInterval: Double = 0
    }
    private var counts = Counts()
    private var testFault: MediaFault?

    // Explicitly armed for the loopback outage test only. All times use system uptime.
    private var recoveryEvents: [(String, Double)]?
    func beginRecoveryTrace() {
        precondition(address.host == "127.0.0.1")
        queue.sync { recoveryEvents = [] }
    }
    var recoveryTrace: [(String, Double)] { queue.sync { recoveryEvents ?? [] } }
    private func traceRecovery(_ name: String) {
        guard let count = recoveryEvents?.count, count < 128 else { return }
        if name == "limited" || name == "delta" {
            let recent = recoveryEvents?.reversed().prefix { $0.0 == "limited" || $0.0 == "delta" }
            if recent?.contains(where: { $0.0 == name }) == true { return }
        }
        recoveryEvents?.append((name, now))
    }
    var testKeyRequestSpacing: Double { queue.sync { requestInterval } }
    var mediaCounters: Counts { queue.sync { counts } }
    // Synthetic loopback milestones only. One timestamp per event, never the payload.
    private var milestones: [String: Double]?
    func beginUnlockTrace() {
        precondition(address.host == "127.0.0.1")
        queue.sync { milestones = [:] }
    }
    var unlockTrace: [String: Double] { queue.sync { milestones ?? [:] } }
    private func mark(_ name: String) {
        guard milestones != nil, milestones?[name] == nil else { return }
        milestones?[name] = now
    }
    var testDiagnosticRepair: StreamDiagnostics.Repair? { queue.sync { monitor?.value.recovery } }
    func testMedia(_ fault: MediaFault) {
        precondition(address.host == "127.0.0.1")
        queue.sync {
            testFault = fault
            if fault == .silence { traceRecovery("block") }
            if fault == .pass || fault == .repair { traceRecovery("resume") }
        }
    }

    // Deterministic congestion for a paired, synthetic localhost host only.
    func simulateBacklog() {
        precondition(address.host == "127.0.0.1")
        queue.async {
            self.pressure.observe(rtt: 0.012, at: self.now)
            self.pressure.observe(rtt: 0.300, at: self.now)
            self.sendViewport()
        }
    }

    // Exercise the real teardown and surface selection without starting a connection.
    func replayDisconnect() {
        queue.sync {
            precondition(connection == nil && identity == nil)
            closeTransport()
        }
    }

    func replayDecoderCheck() {
        queue.sync {
            precondition(connection == nil && identity == nil)
            checkDecoder()
        }
    }

    var replaySurfaces: [MacSurface] {
        queue.sync {
            precondition(connection == nil && identity == nil)
            return sentSurfaces
        }
    }

    // Replay synthetic packets on the transport queue in an unstarted test session.
    func replay(_ header: StreamHeader, _ data: Data) {
        queue.sync {
            precondition(connection == nil && identity == nil)
            handle(header, data)
        }
    }
    #endif

    private func handle(_ header: StreamHeader, _ data: Data) {
        #if DEBUG
        if milestones != nil {
            if header.kind == .frame { mark(header.isKeyframe ? "key" : "delta") }
            if header.kind == .parameterSets { mark("config") }
        }
        #endif
        switch header.kind {
        case .macFileDrag:
            if serviceReady, list?.macFileDrag == true, data.count <= 1024,
               let offer = Wire.decode(MacDrag.self,from:data), offer.operation == "offer", offer.id > 0,
               offer.source == list?.active, let name = offer.name, !name.isEmpty, name == FileNames.clean(name) {
                notify(.dragFile(offer))
            }
        case .fileChunk:
            if serviceReady { filePipe.chunk(data) }
        case .fileTransfer:
            if serviceReady, let message = FileTransfer.parse(data) { filePipe.handle(message) }
        case .appList:
            guard list?.locked != true, list?.offConsole != true,
                  let entries = Wire.decode([AppInfo].self, from: data) else { return }
            var known = Set<String>()
            installed = entries.filter { !$0.name.isEmpty && !$0.bundleID.isEmpty && known.insert($0.bundleID).inserted }
            publishApps()
        case .macSurfaceFrame: extraFrame(data, key: header.isKeyframe)
        case .macSurfaces:
            if let spec = Wire.decode(MacSurface.self, from: data), sentSurfaces.contains(spec) {
                services?(.surface(spec, nil))
            }
        case .audio:
            if playSound && serviceReady {
                #if DEBUG
                if traceAV { sound.testPacketStamp = header.timestamp }
                #endif
                sound.receive(data)
                #if DEBUG
                if replayAudio, case .packets = AudioMessage.parse(data) {
                    replayedPackets += 1
                    sound.receive(data)
                }
                #endif
            }
        case .macMenu:
            if serviceReady, menuRequested, !waitingForSource, let menu = Wire.decode(MacMenu.self, from: data) {
                services?(.menu(menu))
            }
        case .clipboard:
            guard serviceReady, receivesText || receivesImages, (list?.clipboard ?? 0) >= 1,
                  let entry = Wire.decode(Clipboard.self, from: data), entry.stop != true else { return }
            if receivesText, let text = entry.text, entry.image == nil, TextTransfer.accepts(text) {
                services?(.clipboard(text))
            } else if receivesImages, (list?.clipboard ?? 0) >= ClipboardPolicy.imageGeneration,
                      entry.text == nil, let image = entry.image, image.count <= Clipboard.maxImageBytes,
                      Clipboard.imageType(image) != nil {
                services?(.clipboardImage(image))
            }
        case .macProgress: progress(data)
        case .pong:
            guard data.count == 8, list?.macStreamPriority == true, list?.active == .desktop else { return }
            let sent = Double(bitPattern: data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian })
            let previous = pressure.level
            let time = now
            pressure.observe(rtt: time - sent, at: time)
            if previous != pressure.level { sendViewport() }
        case .goodbye:
            let reason = Wire.decode(Goodbye.self, from: data)
            if reason?.reconnect == true { lost() }
            else { end(reason?.reason == Goodbye.update ? "This host requires a newer viewer." : "Host ended the session. Check pairing and access.") }
        case .windowList:
            guard var incoming = Wire.decode(WindowList.self, from: data) else { return end("Invalid window list.") }
            // A Host can withdraw a capability without closing the connection.
            if list?.macSurfaces == true && incoming.macSurfaces != true { closeSurfaces() }
            if list?.macFeedback == true && incoming.macFeedback != true { resetFeedback() }
            if list?.acceptsMacRequest(.macQoE, version: labVersion) == true,
               !incoming.acceptsMacRequest(.macQoE, version: labVersion) { resetQuality() }
            let restricted = incoming.locked == true || incoming.offConsole == true
            if restricted { incoming.windows = [] }
            let changedDesktop = Self.changedDesktop(from: list, to: incoming)
            if changedDesktop || (incoming.locked == true) != (list?.locked == true) ||
                (incoming.offConsole == true) != (list?.offConsole == true) {
                sink.endPresentation()
            }
            #if DEBUG
            if !restricted && list?.locked == true { milestones?.removeAll(); mark("clear") }
            #endif
            let previous = list?.active
            let first = list == nil
            if changedDesktop || incoming.active != list?.active ||
                incoming.locked != list?.locked || incoming.offConsole != list?.offConsole {
                receivedColor = nil
                if !first, monitor != nil { monitor = DiagnosticMonitor() }
                resetFeedback()
                recovery = MediaRecovery()
                waitingForReference = false
                clearDetail()
                configured = .none
                width = 0
                height = 0
                frames = 0
                bytes = 0
            }
            if restricted {
                closeSurfaces()
                clearApps()
                if receivesText || receivesImages { send(.clipboard, Wire.encode(Clipboard(stop: true))) }
                receivesImages = false
                receivesText = false
                menuRequested = false
                if list?.locked != true { sound.stop() }
                closeWindowSinks()
                requested = .desktop
                waitingForSource = false
            }
            if (incoming.clipboard ?? 0) < 1 {
                receivesImages = false
                receivesText = false
            } else if receivesImages && (incoming.clipboard ?? 0) < ClipboardPolicy.imageGeneration {
                receivesImages = false
                sendClipboardChoice()
            }
            followBackgroundSizes(incoming)
            list = incoming
            if changedDesktop { loginObserver?.invalidate(); loginObserver = nil }
            updateLoginObservation()
            if !serviceReady || (incoming.files ?? 0) < 1 { filePipe.reset() }
            retries = 0
            if measureFrames && syntheticDocument {
                guard incoming.macVideoLab == 2, incoming.locked != true, incoming.offConsole != true else {
                    return end("Synthetic document unavailable")
                }
                if first {
                    send(.changeSettings, Wire.encode(HostSettingsChange(maxFPS: 60, bitrate: 40_000_000, captureScale: 2)))
                }
            } else if measureFrames {
                guard incoming.macVideoLab == 1, incoming.locked != true, incoming.offConsole != true,
                      let fixture = incoming.windows.first(where: {
                        $0.bundleID == "local.sill.rows7475" && $0.title == "Sill 7475 Rows"
                      }) else { return end("Fixture unavailable") }
                if first {
                    requested = .window(fixture.id)
                    windows[fixture.id] = sink
                    send(.changeSettings, Wire.encode(HostSettingsChange(maxFPS: 60, bitrate: 40_000_000, captureScale: 2)))
                }
                guard requested == .window(fixture.id) else { return end("Fixture changed") }
            }
            if first {
                sendViewport()
                if case .window(let id) = requested, !incoming.windows.contains(where: { $0.id == id }) {
                    requested = .desktop
                }
                nextPick = now + 1
                retriesLeft = 3
                waitingForSource = incoming.active != requested
                send(.selectSource, Wire.encode(requested))
            } else if incoming.active == requested {
                waitingForSource = false
            } else if incoming.locked != true, incoming.offConsole != true, retriesLeft > 0,
                      !waitingForSource, incoming.active != previous {
                // A late acknowledgement can arrive after focus already returned
                // to the previous source. Retry the last local choice, bounded by tick().
                waitingForSource = true
                nextPick = now
            }
            if restricted {
                skippedSourceKey = false
            } else if !waitingForSource, skippedSourceKey, incoming.active == requested {
                // A still source might never repaint. Use the existing bounded
                // recovery path once we know where the next key belongs.
                skippedSourceKey = false
                requestKeyframe()
            }
            syncSurfaces()
            notify(.ready(incoming))
            publishApps()
            followDesktopRequest()
        case .hostSettings:
            if let state = Wire.decode(HostSettingsState.self, from: data) {
                settings = state
                updateLoginObservation()
                if state.sessionPaired != true {
                    if monitor != nil { monitor = DiagnosticMonitor() }
                    receivesImages = false
                    receivesText = false
                    menuRequested = false
                    clearApps()
                    sound.stop()
                    closeSurfaces()
                }
                syncSurfaces()
                notify(.settings(state))
                publishApps()
                followDesktopRequest()
            }
        case .macTextRef:
            guard reuse, text, negotiated == .c444, list?.macFeedback == true, serviceReady,
                  header.timestamp == lastVideoToken, configured == requested, list?.active == configured,
                  !waitingForSource, patched == nil, activeSink?.needsKeyframe == false, data.count == 8 else { return }
            guard let patch = cache.resolve(data), patch.region.width == width, patch.region.height == height else {
                send(.macTextMiss, data, timestamp: header.timestamp)
                #if DEBUG
                inspectFeedback?(.macTextMiss, data.count)
                #endif
                return
            }
            #if DEBUG
            inspectFeedback?(.macTextRef, data.count)
            #endif
            patched = configured
            notify(.detail(configured, patch))
        case .macText:
            guard text, negotiated == .c444, list?.macVideoLab == labVersion, header.timestamp == lastVideoToken,
                  list?.locked != true, list?.offConsole != true, configured == list?.active, requested == configured,
                  !waitingForSource, patched == nil, activeSink?.needsKeyframe == false,
                  let patch = TextPatch.decode(data, stamp: header.timestamp),
                  patch.region.width == width, patch.region.height == height else { return }
            if reuse { cache.remember(patch, stamp: header.timestamp) }
            #if DEBUG
            inspectFeedback?(.macText, data.count)
            #endif
            if measureFrames { print("detail", ProcessInfo.processInfo.systemUptime, header.timestamp, data.count) }
            patched = configured
            notify(.detail(configured, patch))
        case .parameterSets:
            clearDetail()
            // Capture may start before the Host announces the new source.
            // These packets carry no window ID. Preserve the old picture.
            guard !waitingForSource else { return }
            // Only a new set after the host's source announcement can route a keyframe.
            // Focus requests never redirect frames from a stream still in flight.
            guard let list else { return }
            if configured != list.active {
                configured = list.active
                activeSink?.reset()
            }
            if measureFrames && (configured != requested || (!syntheticDocument && configured == .desktop)) { configured = .none; return }
            guard let sink = activeSink else { configured = .none; return }
            if let size = sink.configure(data) {
                receivedColor = ParameterSets(encoded: data).flatMap(StudioColor.inspect)
                notify(.color(receivedColor))
                width = Int(size.width)
                height = Int(size.height)
            } else { requestKeyframe() }
        case .frame:
            guard !waitingForSource else {
                if header.isKeyframe { skippedSourceKey = true }
                return
            }
            clearDetail()
            frames += 1
            bytes += data.count
            guard let sink = activeSink else { return }
            guard !waitingForReference || header.isKeyframe else { return }
            guard sink.submit(data, key: header.isKeyframe) else {
                recording?.value.recovery = .rejectedFrame
                if measureFrames { print("rejected", now, header.timestamp, data.count) }
                requestKeyframe()
                return
            }
            if measureFrames { print("frame", ProcessInfo.processInfo.systemUptime, header.timestamp, data.count) }
            #if DEBUG
            if traceAV && submissions.count < 2048 {
                submissions.append((header.timestamp, ProcessInfo.processInfo.systemUptime))
            }
            if testFault != nil { counts.frames += 1 }
            #endif
            #if DEBUG
            if header.isKeyframe { traceRecovery("enqueued") }
            mark("accepted")
            #endif
            if header.isKeyframe, configured == .desktop { loginObserver?.submitted(at: now) }
            recording?.admitted(now)
            recovery.admitted(header.timestamp)
            waitingForReference = false
            lastVideoToken = header.timestamp
            if list?.macVideoLab == labVersion, controlsFrames || measureFrames {
                var bits = header.timestamp.bitPattern.bigEndian
                send(.macReceipt, withUnsafeBytes(of: &bits) { Data($0) })
                #if DEBUG
                inspectFeedback?(.macReceipt, 8)
                #endif
            }
            if measureFrames && header.isKeyframe && configured == .desktop {
                notify(.windowVideo(0,width,height))
            }
            if header.isKeyframe, case .window(let id) = configured {
                notify(.windowVideo(id, width, height))
            }
        default: break
        }
    }

    package func fit(_ viewport: Viewport) {
        queue.async {
            guard ViewportBounds.refusal(viewport) == nil, self.viewport != viewport else { return }
            self.viewport = viewport
            self.sendViewport()
        }
    }

    package func select(_ source: StreamSource) {
        queue.async {
            guard let list = self.list, list.offConsole != true, list.locked != true else { return }
            if self.requested == source && self.waitingForSource { return }
            self.pendingDesktop = nil
            self.skippedSourceKey = false
            self.requested = source
            self.syncSurfaces()
            self.nextPick = self.now + 1
            self.retriesLeft = 3
            self.waitingForSource = list.active != source
            if self.waitingForSource { self.send(.selectSource, Wire.encode(source)) }
        }
    }

    package func nextDisplay() {
        queue.async {
            guard let list = self.list, list.active == .desktop, (list.desktopDisplays ?? 0) > 1,
                  list.locked != true, list.offConsole != true else { return }
            self.pendingDesktop = nil
            self.send(.nextDisplay)
        }
    }

    /// Only a confirmed user action can enable a desktop or change capture quality.
    /// A viewport or a reconnect by itself must never issue these writes.
    package func useRetinaDesktop(_ viewport: Viewport) {
        queue.async {
            self.pendingDesktop = nil
            guard let list = self.list, list.active == .desktop, list.locked != true, list.offConsole != true,
                  (list.desktopByName ?? 0) >= DesktopDisplays.byNameGeneration,
                  let state = self.settings, state.sessionPaired == true,
                  let enabled = state.settings.virtualDesktop, let desktop = state.virtualDesktopState,
                  desktop.available, desktop.matchesDevice != false, ViewportBounds.refusal(viewport) == nil
            else { return self.notify(.desktopNotice("Use an available Virtual Desktop set to This Device.")) }
            if self.viewport != viewport {
                self.viewport = viewport
                self.sendViewport()
            }
            let token = UUID()
            self.pendingDesktop = token
            let change = HostSettingsChange(captureScale: state.settings.captureScale < 1.5 ? 2 : nil,
                                            virtualDesktop: enabled ? nil : true)
            if !change.isEmpty { self.send(.changeSettings, Wire.encode(change)) }
            self.followDesktopRequest()
            self.queue.asyncAfter(deadline: .now() + 10) { [weak session = self] in
                guard let self = session, self.pendingDesktop == token else { return }
                self.pendingDesktop = nil
                self.notify(.desktopNotice(self.settings?.virtualDesktopState?.note ?? "Virtual Desktop is not ready."))
            }
        }
    }

    // The host can announce the new settings and the named display in either order.
    private func followDesktopRequest() {
        guard pendingDesktop != nil, let list, let settings else { return }
        guard list.locked != true, list.offConsole != true, settings.sessionPaired == true,
              settings.virtualDesktopState?.matchesDevice != false else {
            pendingDesktop = nil
            return
        }
        if settings.virtualDesktopState?.shown == true && list.desktopVirtual == nil &&
            settings.settings.captureScale >= 1.5 {
            pendingDesktop = nil
            return
        }
        guard settings.settings.captureScale >= 1.5, settings.settings.virtualDesktop == true,
              let virtual = list.desktopVirtual,
              (list.desktopByName ?? 0) >= DesktopDisplays.byNameGeneration else { return }
        pendingDesktop = nil
        requested = .desktop
        if list.desktopDisplay != virtual { send(.nextDisplay, DesktopDisplays.virtualDesktopAsk) }
    }

    package func showVirtual() {
        queue.async {
            guard let list = self.list, list.offConsole != true, list.locked != true,
                  list.desktopVirtual != nil,
                  (list.desktopByName ?? 0) >= DesktopDisplays.byNameGeneration else { return }
            self.pendingDesktop = nil
            self.requested = .desktop
            self.send(.nextDisplay, DesktopDisplays.virtualDesktopAsk)
        }
    }

    package func refreshPicture() {
        queue.async { [weak self] in
            guard let self, self.serviceReady else { return }
            if self.list?.macVideoLab == self.labVersion, self.viewport != nil {
                self.sendViewport(refresh: true)
            } else {
                self.requestKeyframe()
            }
            for spec in self.sentSurfaces where spec.visible {
                self.send(.macSurfaces, Wire.encode(spec))
            }
        }
    }
    package enum HostChoice { case retina(Bool), virtualDesktop(Bool), rate(Int), fps(Int), speed(Bool) }

    /// Explicit Host menu actions only. Changing the Viewer size never changes a host preference.
    package func change(_ choice: HostChoice) {
        queue.async {
            guard let list = self.list, list.offConsole != true, list.locked != true,
                  let state = self.settings, state.sessionPaired == true else { return }
            self.pendingDesktop = nil
            let change: HostSettingsChange
            switch choice {
            case .rate(let bits):
                guard SettingsChoices.bitrate.contains(bits) else { return }
                change = HostSettingsChange(bitrate: bits)
            case .fps(let fps):
                guard SettingsChoices.frameRates(offered: state.frameRates).contains(fps) else { return }
                change = HostSettingsChange(maxFPS: fps)
            case .speed(let on): change = HostSettingsChange(prioritizeSpeed: on)
            case .retina(let on): change = HostSettingsChange(captureScale: on ? 2 : 1)
            case .virtualDesktop(let on):
                guard state.settings.virtualDesktop != nil,
                      !on || state.virtualDesktopState?.available == true else { return }
                change = HostSettingsChange(virtualDesktop: on)
            }
            self.send(.changeSettings, Wire.encode(change))
        }
    }

    static func loginInput(_ event: InputEvent, source: StreamSource, paired: Bool?, offConsole: Bool?) -> Bool {
        guard paired == true, offConsole != true, source == .desktop else { return false }
        switch event {
        case .pointer, .key: return true
        default: return false
        }
    }

    // Check on the transport queue, after any disconnect or console transition.
    // Never borrow another surface's first frame to enable input.
    private func acceptsInput(from source: StreamSource) -> Bool {
        guard let list, list.active == source, requested == source,
              !waitingForSource, list.offConsole != true else { return false }
        switch source {
        case .desktop: return sink.hasSubmittedFrame
        case .window(let id): return windows[id]?.hasSubmittedFrame == true
        case .none: return false
        }
    }

    package func gesture(_ name: String, from source: StreamSource) {
        queue.async {
            guard let list = self.list, self.acceptsInput(from: source),
                  list.locked != true, self.settings?.sessionPaired == true,
                  (list.gestures ?? 0) >= TrackpadGesture.generation, TrackpadGesture.names.contains(name) else { return }
            self.send(.gesture, Wire.encode(TrackpadGesture(gesture: name)))
        }
    }

    package func input(_ event: InputEvent, from source: StreamSource = .desktop) {
        queue.async {
            guard let list = self.list, self.acceptsInput(from: source),
                  Self.supportsInput(event, list: list) else { return }
            if list.locked == true {
                guard Self.loginInput(event, source: source, paired: self.settings?.sessionPaired, offConsole: list.offConsole) else { return }
            }
            if case .inputSource = event, !InputSource.macTakes(list.inputSource) { return }
            self.send(.input, Wire.encode(event))
        }
    }
}
