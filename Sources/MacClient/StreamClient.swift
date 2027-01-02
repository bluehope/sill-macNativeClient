import AppKit
import Combine
import Network
import StreamProtocol

/// The session with another Mac, as this app's windows and menus see it: what its host says (the published state), and what
/// goes back to it. SessionLink has the connection, StreamClient+Macs the finding and pairing of Macs. Main thread, but for
/// the picture's callbacks, which run on the network queue.
final class StreamClient: ObservableObject {
    struct Session { var macID: String? }
    struct LinkStats: Equatable { var fps: Int; var ageMs: Int?; var rttMs: Int? }
    struct CursorShape { let image: NSImage; let hotspot: CGPoint; let size: CGSize }

    // The session
    @Published var status = "Looking for Macs on this network"
    @Published private(set) var connected = false
    private(set) var connectedAt: Date?
    private(set) var session: Session?
    @Published private(set) var linkStats: LinkStats?

    // What the host says
    @Published private(set) var macName = ""
    @Published private(set) var windows: [WindowInfo] = []
    @Published private(set) var active: StreamSource = .none
    @Published private(set) var apps: [AppInfo] = []
    @Published private(set) var icons: [String: NSImage] = [:]
    @Published private(set) var thumbnails: [UInt32: NSImage] = [:]
    @Published private(set) var hostSettings: StreamSettings?
    @Published private(set) var menus = MacMenuState()
    private(set) var hostVersion: String?
    /// The list as it came, for what the host takes: a message goes only to a host that says it takes it.
    private var list: WindowList?
    @Published private(set) var hostClipboard: Int?
    @Published private(set) var hostSideStreams = 0
    @Published private(set) var hostRebuildDesk = false
    /// The other Mac is locked, or another user is on its screen: said over its picture (SessionNotice).
    @Published private(set) var lockNotice: String?
    @Published private(set) var hostBadges: [String: String] = [:]
    @Published private(set) var hostDisplays: [DisplayInfo] = []
    @Published private(set) var desktopDisplay: UInt32?
    var hostMiddleButton: Bool { list?.middleButton == true }
    var hostSideButtons: Bool { list?.sideButtons == true }
    /// Its list has no windows then, and they are there again after the unlock.
    var hostLocked: Bool { list?.locked == true }
    var hostVideoColors: Bool { (list?.videoColors ?? 0) >= VideoColor.generation }
    /// The color the picture came in, from its parameter sets. On the main thread.
    @Published private(set) var videoColor: VideoColor?
    var hostInputSource: Bool { InputSource.macTakes(list?.inputSource) }
    var hostFileDrop: Bool { list?.fileDrop == true }
    var hostLiveDrag: Bool { list?.liveDrag == true }
    var hostDockMenu: Bool { list?.dockMenu == true }
    /// The Desktop's stops on the other Mac (its displays, and the Virtual Desktop after them).
    var hostDesktopStops: Int { list?.desktopDisplays ?? 1 }
    /// The Virtual Desktop can be shown: the host makes it the size of the window here and follows it (kind 9).
    /// On a Mac with no screen it is the only display, and no stop to step to.
    var hostVirtualDesktop: Bool {
        guard (list?.desktopByName ?? 0) >= DesktopDisplays.byNameGeneration else { return false }
        return list?.desktopVirtual != nil || hostDisplays.contains { $0.id == DisplayInfo.virtualDesktop }
    }
    var showsVirtualDesktop: Bool {
        guard active == .desktop, hostVirtualDesktop else { return false }
        return desktopDisplay == DisplayInfo.virtualDesktop || (list?.desktopVirtual != nil && list?.desktopVirtual == list?.desktopDisplay)
    }

    // The picture, on the network queue
    let displayView = HEVCDisplayView()
    @Published private(set) var videoSize = CGSize.zero
    lazy var onParameterSets: ((ParameterSets) -> Void)? = { [displayView] in displayView.apply($0) }
    lazy var onFrame: ((Data, Bool) -> Void)? = { [displayView] in displayView.enqueue($0, isKeyframe: $1) }
    var onSideParameterSets: ((UInt32, ParameterSets) -> Void)?
    var onSideFrame: ((UInt32, Data, Bool) -> Void)?
    var onWindowListActive: ((StreamSource, UInt32?) -> Void)?

    // Messages for one part of the app each, on the main thread
    var onAudio: ((Data) -> Void)?
    var onClipboard: ((Clipboard) -> Void)?
    var onMoved: (() -> Void)?
    var onTakenBack: (([UInt32]) -> Void)?
    var onDockMenu: ((DockMenu) -> Void)?
    var onDragOffer: ((DragOffer) -> Void)?
    var onFileChunk: ((Data) -> Void)?
    private(set) var cursorShape: CursorShape? { didSet { onCursorShapeChange?(cursorShape) } }
    var onCursorShapeChange: ((CursorShape?) -> Void)?
    /// The other Mac's pointer when someone there moves it, as a fraction of the picture; nil while this Mac has it.
    var onPointerChange: ((CGPoint?) -> Void)?
    private var theirPointer: CGPoint? { didSet { onPointerChange?(theirPointer) } }

    // Finding and pairing (StreamClient+Macs)
    @Published var macs: [FoundMac] = []
    @Published var savedMacs = SavedMacs.load() { didSet { SavedMacs.save(savedMacs); listMacs() } }
    @Published var pairing = Pairing.idle
    @Published var homeAsk: HomeAsk?
    @Published var pendingLink: PairLink?
    var browser: NWBrowser?
    var found: [NWBrowser.Result] = []
    var pairingLink: SessionLink?

    /// Whether the client asks for the Desktop itself when a session starts; the app opens it as a window instead.
    var picksDesktopItself = true
    let queue = DispatchQueue(label: "sill.viewer.session", qos: .userInteractive)
    private(set) var link: SessionLink?
    private var plan: DialPlan?
    private var retry: DispatchWorkItem?
    /// The session's connection went, and this Mac is trying to get it back: its windows stay.
    @Published private(set) var reconnecting = false
    private let paths = NWPathMonitor()
    private var failures = 0
    /// Sill quit on the other Mac: looked for again for about four minutes, and no longer, as it may be meant to stay so.
    private var quitThere = false
    private(set) var lastViewport: Viewport?
    private var lastInputAt = 0.0
    private var menuToken = 1, menuKey = 1
    private var menuCompletions: [Int: (MacMenuState.Content) -> Void] = [:]
    private var settingsToken = 1

    init() {
        displayView.onVideoSize = { [weak self] in self?.videoSize = $0 }
        paths.pathUpdateHandler = { [weak self] path in if path.status == .satisfied { self?.networkChanged() } }
        paths.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.networkChanged()
        }
    }

    /// Another network, or this Mac woke up: a session is checked, and one being tried again is tried now.
    private func networkChanged() {
        if let link { return link.checkNow() }
        guard plan != nil else { return }
        retry?.cancel()
        failures = 0
        dial()
    }

    // MARK: The session

    /// How to reach one Mac: its addresses in the order to try, and the trust they all share.
    struct DialPlan {
        var name: String
        var macID: String?
        var endpoints: [NWEndpoint]
        var trust: SessionLink.Trust
    }

    func connect(_ plan: DialPlan) {
        add([])   // the last Mac's
        disconnectLink()
        reconnecting = false
        quitThere = false
        self.plan = plan
        failures = 0
        session = Session(macID: plan.macID)
        status = "Connecting to \(plan.name)…"
        dial()
    }

    private func dial() {
        guard let plan, !plan.endpoints.isEmpty else { return }
        let identity = plan.trust.isPlain ? nil : DeviceIdentity.loadOrCreate()
        guard plan.trust.isPlain || identity != nil else { return ended("This Mac’s key could not be read from the Keychain.") }
        let link = SessionLink(to: plan.endpoints[failures % plan.endpoints.count], trust: plan.trust, identity: identity, queue: queue)
        self.link = link
        let meter = LinkMeter(link: link, pressed: { [weak self, weak link] level in
            DispatchQueue.main.async { guard let self, self.link === link else { return }; self.pressure = level; self.sendLastViewport() }
        }) { [weak self, weak link] stats in
            self?.files.tick()
            DispatchQueue.main.async { guard let self, self.link === link, self.connected else { return }; self.linkStats = stats }
        }
        link.onMessage = { [weak self, weak link] header, data in
            guard let self, let link else { return }
            meter.took(header, data)
            self.receive(header, data, from: link)
        }
        link.onEnd = { [weak self, weak link] why in
            meter.stop()
            DispatchQueue.main.async { guard let self, self.link === link else { return }; self.lost(why) }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        var hello = Hello(appVersion: version, protocol: SillProtocol.current, device: "Mac", name: Host.current().localizedName)
        hello.audio = AudioCodec.devicePlays
        hello.files = FilePolicy.deviceTakes
        if Self.startsOnVirtualDesktop { hello.desktopStart = DesktopDisplays.startGeneration }
        link.start { link in
            link.send(.hello, Wire.encode(hello))   // the first message of every session
            meter.start()
        }
    }

    func disconnect() {
        plan = nil
        add([])
        disconnectLink()
        reconnecting = false
        status = "Looking for Macs on this network"
    }

    private func disconnectLink() {
        retry?.cancel()
        link?.cancel()
        link = nil
        session = nil
        clearSession()
    }

    /// Nothing of one session may describe the next.
    private func clearSession() {
        connected = false
        connectedAt = nil
        linkStats = nil
        lockNotice = nil
        pressure = 0
        list = nil
        (hostVersion, hostSettings, hostClipboard, cursorShape, theirPointer, desktopDisplay, videoColor) = (nil, nil, nil, nil, nil, nil, nil)
        (windows, apps, hostDisplays, hostBadges, thumbnails) = ([], [], [], [:], [:])
        (hostSideStreams, hostRebuildDesk, active, videoSize) = (0, false, .none, .zero)
        settle(menus.reset())
        queue.async { [displayView, files] in displayView.clear(); files.reset() }
    }

    private func lost(_ why: SessionLink.End) {
        let name = plan?.name ?? "The Mac"
        if connected, why == .lost { reconnecting = true }
        link = nil
        clearSession()
        switch why {
        case .otherKey: return ended("Another Mac answered at \(name)’s address. Pair again if it was set up anew.")
        case .refused: return ended("\(name) did not accept this Mac. Pair again.")
        case .lost: break
        }
        // Every address once at once, then again after 1, 2, 4 and at most 8 seconds: a Mac that woke up, or another network.
        failures += 1
        let rounds = failures / max(1, plan?.endpoints.count ?? 1)
        guard plan != nil, (reconnecting && !quitThere) || rounds <= 30 else { return ended("\(name) cannot be reached.") }
        status = "Reconnecting to \(name)…"
        let wait = failures % max(1, plan?.endpoints.count ?? 1) != 0 ? 0 : min(8, pow(2, Double(rounds - 1)))
        let work = DispatchWorkItem { [weak self] in self?.dial() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func ended(_ why: String) {
        plan = nil
        quitThere = false
        disconnectLink()
        reconnecting = false
        status = why
    }

    // MARK: From the host

    /// On the network queue. The picture goes on from here; the rest hops to the main thread, and only from the current link.
    private func receive(_ header: StreamHeader, _ data: Data, from link: SessionLink) {
        func main(_ work: @escaping (StreamClient) -> Void) {
            DispatchQueue.main.async { [weak self, weak link] in
                guard let self, let link, self.link === link else { return }
                work(self)
            }
        }
        switch header.kind {
        case .parameterSets:
            guard let sets = ParameterSets(encoded: data) else { return }
            onParameterSets?(sets)
            let color = VideoColor.inspect(sets)
            main { if $0.videoColor != color { $0.videoColor = color } }
        case .frame: onFrame?(data, header.isKeyframe)
        case .sideParameterSets:
            if let (window, rest) = SideStreamRequest.unpack(data), let sets = ParameterSets(encoded: rest) { onSideParameterSets?(window, sets) }
        case .sideFrame: if let (window, rest) = SideStreamRequest.unpack(data) { onSideFrame?(window, rest, header.isKeyframe) }
        case .windowList:
            guard let list = Wire.decode(WindowList.self, from: data) else { return }
            onWindowListActive?(list.active, list.displays?.isEmpty == false ? list.desktopDisplayID : nil)
            main { $0.took(list) }
        case .thumbnail:
            if let (id, jpeg) = ImageBlob.decodeThumbnail(data), let image = NSImage(data: jpeg) { main { $0.thumbnails[id] = image } }
        case .appIcon: if let (id, png) = ImageBlob.decodeIcon(data), let image = NSImage(data: png) { main { $0.icons[id] = image } }
        case .appList: if let apps = Wire.decode([AppInfo].self, from: data) { main { $0.apps = apps } }
        case .cursorShape:
            if let (hotspot, size, png) = CursorShapeBlob.decode(data), let image = NSImage(data: png) {
                main { $0.cursorShape = CursorShape(image: image, hotspot: hotspot, size: size) }
            }
        case .macPointer:
            guard let report = Wire.decode(MacPointer.self, from: data), report.seen ?? 0 >= link.inputsSent else { return }
            main { $0.theirPointer = CACurrentMediaTime() - $0.lastInputAt < 0.5 ? nil : report.position.map { CGPoint(x: $0.x, y: $0.y) } }
        case .hostSettings: if let state = Wire.decode(HostSettingsState.self, from: data) { main { $0.hostSettings = state.settings } }
        case .macInfo: if let info = Wire.decode(MacInfo.self, from: data) { main { $0.learned(info) } }
        case .macMenu: if let menu = Wire.decode(MacMenu.self, from: data) { main { $0.took(menu) } }
        case .clipboard:
            if data.count <= ClipboardPolicy.maxPayload, let clip = Wire.decode(Clipboard.self, from: data) { main { $0.onClipboard?(clip) } }
        case .audio: onAudio?(data)
        case .fileChunk: files.chunk(data)
        case .fileTransfer: if let message = FileTransfer.parse(data) { files.handle(message) }
        case .takenBack: if let back = Wire.decode(TakenBack.self, from: data) { main { $0.onTakenBack?(back.windows) } }
        case .dockMenu: if let menu = Wire.decode(DockMenu.self, from: data) { main { $0.onDockMenu?(menu) } }
        case .dragOffer: if let offer = Wire.decode(DragOffer.self, from: data) { main { $0.onDragOffer?(offer) } }
        case .goodbye:
            let goodbye = Wire.decode(Goodbye.self, from: data)
            if goodbye?.reason == Goodbye.quit {
                main { ($0.reconnecting, $0.quitThere) = (true, true) }     // perhaps only to start again
            } else if goodbye?.reconnect != true {
                main { $0.ended(goodbye?.reason == Goodbye.update ? "\($0.macName) needs a newer Sill on this Mac." : goodbye?.message ?? "\($0.macName) ended the session.") }
            }
        default: break   // a message this app has no use for, or one from a newer host
        }
    }

    private func took(_ list: WindowList) {
        let first = !connected
        self.list = list
        macName = list.macName
        hostVersion = list.hostVersion
        if windows != list.windows { windows = list.windows }
        if hostClipboard != list.clipboard { hostClipboard = list.clipboard }
        if hostSideStreams != list.sideStreams ?? 0 { hostSideStreams = list.sideStreams ?? 0 }
        if hostRebuildDesk != (list.rebuildDesk == true) { hostRebuildDesk = list.rebuildDesk == true }
        let notice = SessionNotice.words(locked: list.locked == true, offConsole: list.offConsole == true, paired: plan?.trust.isPlain == false)
        if lockNotice != notice { lockNotice = notice }
        if hostBadges != list.badges ?? [:] { hostBadges = list.badges ?? [:] }
        if list.locked != true {   // a locked Mac lists none: its windows here stay as they are
            if hostDisplays != list.displays ?? [] { hostDisplays = list.displays ?? [] }
            if desktopDisplay != list.desktopDisplayID { desktopDisplay = list.desktopDisplayID }
        }
        if active != list.active { active = list.active }
        guard first else { return }
        failures = 0
        quitThere = false
        defer { reconnecting = false }
        if !addedDisplays.isEmpty { add(addedDisplays) }   // the host keeps them for a while after a connection goes
        connected = true   // over TLS the first list is what says the Mac took this key
        connectedAt = Date()
        status = "Connected to \(list.macName)"
        send(.fetchMenu, payload: Wire.encode(FetchMenu(token: nextMenuToken())))
        takesSound(AudioPlayer.enabled)
        if let viewport = lastViewport {
            lastViewport = nil
            sendViewport(viewport)
        }
        if picksDesktopItself, list.active == .none { select(.desktop) }
    }

    // MARK: To the host

    func send(_ kind: StreamMessageKind, payload: Data) { queue.async { [link] in link?.send(kind, payload) } }

    func sendInput(_ event: InputEvent) {
        guard connected, takes(event) else { return }
        lastInputAt = CACurrentMediaTime()
        if theirPointer != nil { theirPointer = nil }
        queue.async { [link] in link?.send(event) }
    }

    /// Whether the host said it takes this input. An older host cannot decode a newer case.
    private func takes(_ event: InputEvent) -> Bool {
        switch event {
        case .pointer(let action, _, _):
            guard let button = action.auxiliary else { return true }
            return button == .middle ? hostMiddleButton : hostSideButtons
        case .inputSource: return hostInputSource
        case .magnify, .rotate: return (list?.pinch ?? 0) >= Pinch.generation
        default: return true
        }
    }

    /// A scroll or a hover over a window shown here but not the streamed one.
    func sendWindowInput(_ window: UInt32, _ event: InputEvent) {
        guard connected, list?.windowInput == true, WindowInput.allowed(event) else { return }
        queue.async { [link] in link?.send(event, window: window) }
    }

    @discardableResult
    func sendGesture(_ gesture: TrackpadGestures.Gesture, fingers: Int) -> Bool {
        var windowStreams = false
        if case .window = active { windowStreams = true }
        let plan = TrackpadGestures.sending(switchOn: true, connected: connected, hostGestures: list?.gestures,
                                            generation: TrackpadGesture.generation, windowStreams: windowStreams)
        guard plan.send else { return false }
        if plan.desktopFirst { select(.desktop) }
        send(.gesture, payload: Wire.encode(TrackpadGesture(gesture: gesture.rawValue, fingers: fingers)))
        return true
    }

    /// A session starts on the Virtual Desktop, on a host that has it turned on. Anywhere else, on the Mac's main display.
    static var startsOnVirtualDesktop: Bool {
        get { UserDefaults.standard.object(forKey: "SillClient.startOnVirtualDesktop") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "SillClient.startOnVirtualDesktop") }
    }

    // MARK: Displays added to the other Mac

    var hostAddsDisplays: Bool { (list?.addedDisplays ?? 0) >= AddedDisplay.generation }
    /// Those this Mac asked for, for as long as the session lasts: a launch never makes one by itself.
    @Published private(set) var addedDisplays: [AddedDisplay] = []

    func add(_ displays: [AddedDisplay]) {
        guard AddedDisplay.valid(displays) else { return }
        addedDisplays = displays
        if hostAddsDisplays { send(.addedDisplays, payload: Wire.encode(displays)) }
    }

    /// The display in `slot`, or a new one in the first free slot, at `size` pixels.
    func addDisplay(_ size: CGSize, slot: UInt32? = nil) {
        guard let slot = slot ?? (1...UInt32(AddedDisplay.limit)).first(where: { s in !addedDisplays.contains { $0.slot == s } }) else { return }
        let side = { (v: CGFloat, range: ClosedRange<Int>) in min(max(Int(v) / 4 * 4, range.lowerBound), range.upperBound) }
        let display = AddedDisplay(slot: slot, width: side(size.width, 1280...5120), height: side(size.height, 720...2880))
        add((addedDisplays.filter { $0.slot != slot } + [display]).sorted { $0.slot < $1.slot })
    }

    func removeDisplay(_ slot: UInt32) { add(addedDisplays.filter { $0.slot != slot }) }

    func showVirtualDesktop() { if hostVirtualDesktop { send(.nextDisplay, payload: DesktopDisplays.virtualDesktopAsk) } }
    func showNextDisplay() { if hostDesktopStops > 1 { send(.nextDisplay, payload: Data()) } }
    /// The captures start again on the other Mac, for a picture that came out black or wrong (kind 42).
    func refreshPicture() { if hostRebuildDesk, connected { send(.rebuildDesk, payload: Data()) } }
    func select(_ source: StreamSource) { send(.selectSource, payload: Wire.encode(source)) }
    func launch(bundleID: String) { send(.launchApp, payload: Wire.encode(LaunchApp(bundleID: bundleID))) }
    func pickDisplay(_ id: UInt32) { send(.pickDisplay, payload: Wire.encode(PickDisplay(display: id))) }

    /// The color asked for: 4:4:4 keeps colored text as sharp as black text. Set to 4:2:0 for this run when this Mac cannot decode it.
    static var wantedColor: VideoColor {
        get { UserDefaults.standard.string(forKey: "SillClient.videoColor").flatMap(VideoColor.init) ?? .c444 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "SillClient.videoColor") }
    }
    private var cannotDecode: Set<VideoColor> = []

    var hostStreamPriority: Bool { list?.streamPriority == true }
    /// Frames before pixels for the picture shown now (StreamPriority), and how far behind the link is (LinkPressure).
    var preferMotion = false { didSet { if preferMotion != oldValue { sendLastViewport() } } }
    private var pressure = 0
    private func sendLastViewport() { if let lastViewport { sendViewport(lastViewport) } }

    func ask(for color: VideoColor) {
        Self.wantedColor = color
        cannotDecode.remove(color)
        if let lastViewport { sendViewport(lastViewport) }
    }

    /// The picture's layer failed on a format this Mac has no decoder for.
    func cannotDecode(_ color: VideoColor) {
        guard color != .c420, cannotDecode.insert(color).inserted, let lastViewport else { return }
        sendViewport(lastViewport)
    }

    func sendViewport(_ viewport: Viewport) {
        var viewport = viewport
        let color = cannotDecode.contains(Self.wantedColor) ? .c420 : Self.wantedColor
        viewport.color = hostVideoColors ? color.rawValue : nil
        if list?.streamPriority == true {
            viewport.preferMotion = preferMotion
            viewport.congestionLevel = preferMotion ? pressure : nil
        }
        guard viewport != lastViewport else { return }
        lastViewport = viewport
        send(.viewport, payload: Wire.encode(viewport))
    }

    func requestSideStreams(_ windows: [UInt32], wholeApp: Bool? = nil, screen: CGSize? = nil) {
        guard hostSideStreams > 0 else { return }
        send(.sideStreams, payload: Wire.encode(SideStreamRequest(windows: windows, wholeApp: wholeApp,
            screen: screen.map { [Double($0.width), Double($0.height)] })))
    }

    // MARK: Files (FileExchange)

    /// What the last transfer said, for the menu.
    @Published private(set) var fileNote: String?
    private lazy var files = FileExchange(emit: { [weak self] kind, payload in self?.link?.send(kind, payload) },
                                          feedback: { [weak self] note in DispatchQueue.main.async { self?.fileNote = note } })
    /// Only a paired Mac that shares files says so, and only one that also gives them has Get Files.
    var hostTakesFiles: Bool { connected && (list?.files ?? 0) >= FilePolicy.takes }
    var hostGivesFiles: Bool { connected && (list?.files ?? 0) >= FilePolicy.gives }

    /// Files dropped on the picture at a fraction of it: saved there, and given to the app under that point.
    func sendFiles(_ urls: [URL], droppedAt point: CGPoint) {
        guard hostTakesFiles else { return }
        queue.async { self.files.offer(urls, at: point) }
    }

    func getFiles(into folder: URL) {
        guard hostGivesFiles else { return }
        queue.async { self.files.request(into: folder) }
    }

    /// Play Sound in the menu: off, the other Mac sends none.
    func takesSound(_ on: Bool) {
        if DeviceTakes.hostSays(list?.deviceTakes) { send(.deviceTakes, payload: Wire.encode(DeviceTakes(sound: on))) }
    }

    /// Only to a Mac that shares its clipboard, and an image only to one that takes images.
    func sendClipboard(_ clip: Clipboard) {
        guard ClipboardPolicy.hostTakes(hostClipboard), clip.image == nil || (hostClipboard ?? 0) >= ClipboardPolicy.imageGeneration,
              let payload = clip.payload(within: ClipboardPolicy.maxPayload) else { return }
        send(.clipboard, payload: payload)
    }

    /// A pick in the settings menu. The Mac's own answer is what shows.
    func changeSettings(_ change: HostSettingsChange) {
        guard hostSettings != nil else { return }
        var change = change
        change.token = settingsToken
        settingsToken += 1
        send(.changeSettings, payload: Wire.encode(change))
    }

    /// The fastest this Mac's screens show.
    static func wantedFPS() -> Int { NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60 }

    // MARK: The remote app's menus (MacMenuState has the rules)

    private func nextMenuToken() -> Int { defer { menuToken += 1 }; return menuToken }

    func fetchTopMenu(id: String, title: String, completion: @escaping (MacMenuState.Content) -> Void) {
        guard let version = menus.version else { return completion(.message(MacMenuState.notConnected)) }
        guard let id = menus.barMenuID(builtID: id, title: title) else { return completion(.message(MacMenuState.changedNote)) }
        fetch(id, version, title, completion)
    }

    func fetchMenu(_ row: MacMenuState.Row, completion: @escaping (MacMenuState.Content) -> Void) {
        guard let id = row.id else { return completion(.message(MacMenuState.changedNote)) }
        fetch(id, row.version, row.title, completion)
    }

    private func fetch(_ id: String, _ version: Int?, _ title: String, _ completion: @escaping (MacMenuState.Content) -> Void) {
        menuKey += 1
        let now = ProcessInfo.processInfo.systemUptime
        switch menus.fetch(id, title: title, version: version, key: menuKey, token: menuToken, now: now) {
        case .settled(let content): completion(content)
        case .joined: menuCompletions[menuKey] = completion
        case .send(let request):
            menuToken += 1
            menuCompletions[menuKey] = completion
            send(.fetchMenu, payload: Wire.encode(request))
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.05) { [weak self] in
                guard let self else { return }
                self.settle(self.menus.expire(now: ProcessInfo.processInfo.systemUptime, timeout: 4, mac: self.macName))
            }
        }
    }

    func pressMenuItem(_ row: MacMenuState.Row) {
        switch menus.press(row, token: menuToken) {
        case .send(let request)?:
            menuToken += 1
            send(.pressMenuItem, payload: Wire.encode(request))
        case .refused?: NSSound.beep()
        case nil: break
        }
    }

    private func took(_ menu: MacMenu) {
        let (done, topChanged, refusal) = menus.receive(menu, now: ProcessInfo.processInfo.systemUptime)
        settle(done)
        if topChanged { MacMenuHub.shared.menusChanged(self) }
        if refusal != nil { NSSound.beep() }
    }

    private func settle(_ done: [MacMenuState.Done]) {
        for d in done { menuCompletions.removeValue(forKey: d.key)?(d.content) }
    }
}

/// Frames, their age and the round trip, each second, said to the host as every device does, and the ping, four a second, that
/// keeps a session alive and says how far behind the link is. On the network queue.
private final class LinkMeter {
    private weak var link: SessionLink?
    private let report: (StreamClient.LinkStats) -> Void
    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var frames = 0
    private var ages: [Double] = [], trips: [Double] = []
    private var pressure = LinkPressure()
    private let pressed: (Int) -> Void

    /// `pressed`: the link's level changed.
    init(link: SessionLink, pressed: @escaping (Int) -> Void, report: @escaping (StreamClient.LinkStats) -> Void) {
        (self.link, self.pressed, self.report) = (link, pressed, report)
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: link?.queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func stop() { timer?.cancel(); timer = nil }

    func took(_ header: StreamHeader, _ data: Data) {
        switch header.kind {
        case .frame:
            frames += 1
            ages.append(max(0, (Date().timeIntervalSince1970 - header.timestamp) * 1000))
        case .pong where data.count >= 8:
            let sent = Double(bitPattern: data.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
            guard sent > 0 else { break }                                   // SessionLink's own question, which has no time
            let now = ProcessInfo.processInfo.systemUptime, before = pressure.level
            trips.append((now - sent) * 1000)
            pressure.observe(rtt: now - sent, at: now)
            if pressure.level != before { pressed(pressure.level) }
        default: break
        }
    }

    private func tick() {
        link?.endIfSilent()
        var now = ProcessInfo.processInfo.systemUptime.bitPattern.bigEndian
        link?.send(.ping, Data(bytes: &now, count: 8))
        ticks += 1
        guard ticks % 4 == 0 else { return }
        func median(_ values: [Double]) -> Int? { values.isEmpty ? nil : Int(values.sorted()[values.count / 2]) }
        func worst(_ values: [Double]) -> Int { values.max().map { Int($0) } ?? -1 }
        let stats = StreamClient.LinkStats(fps: frames, ageMs: median(ages), rttMs: median(trips))
        link?.send(.clientStats, Wire.encode(ClientStats(fps: stats.fps, frameAgeMs: stats.ageMs ?? -1, rttMs: stats.rttMs ?? -1,
                                                         device: "Mac", frameAgeMaxMs: worst(ages), rttMaxMs: worst(trips))))
        report(stats)
        frames = 0
        ages = []
        trips = []
    }
}
