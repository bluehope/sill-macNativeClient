import AppKit
import ServiceManagement
import MacViewerKit
import StreamProtocol

/// The foreground source and opt-in background captures share one connection.
/// Without side streams every window keeps its last full resolution picture.
@MainActor
final class RemoteWindows: NSObject, NSMenuDelegate, NSWindowDelegate {
    var session: ViewerSession? {
        didSet {
            if oldValue !== session {
                if diagnosticPanel != nil { oldValue?.diagnose(nil) }
                if loginPanel != nil { oldValue?.observeLogin(nil) }
                decoderFallback = nil
                if oldValue != nil { clear() }
                workspaceID = nil
                policies.removeAll()
                copies.reset()
                cancelLaunch()
            }
            session?.color(selected)
            session?.progressive(text)
            session?.frameControl(ack)
            session?.feedback(qoe: qoe, cache: reuse)
        }
    }
    var desktop: (() -> Void)?
    weak var mainPicture: PictureView? {
        didSet { if let mainPicture { bindShortcuts(mainPicture) } }
    }
    var requestedDesktop: (() -> CGSize?)?
    private(set) var motion = UserDefaults.standard.bool(forKey: "PreferMotion")
    private var dock: DockProxies?
    private lazy var pill: WindowPill = {
        let panel = WindowPill()
        panel.onRefresh = { [weak self] in self?.refreshPicture() }
        return panel
    }()
    private var pillEnabled: Bool { UserDefaults.standard.bool(forKey: "SillWindowPill") }
    @objc private func refreshPicture() { if !suspended { session?.refreshPicture() } }
    @objc private func togglePill() {
        UserDefaults.standard.set(!pillEnabled, forKey: "SillWindowPill")
        updatePill()
    }
    private func updatePill() {
        let target = pillEnabled && !suspended ? open.values.first(where: { $0.isKeyWindow }) : nil
        pill.show(over: target, title: target?.title ?? "", image: nil, refresh: true)
    }
    @objc private func toggleSystemShortcuts() {
        let capture = SystemKeyTap.shared
        capture.enabled.toggle()
        (NSApp.keyWindow?.firstResponder as? PictureView)?.refreshShortcut()
    }
    private var applications: [AppInfo] = []
    private var allowLaunch = false
    private var awaitingApp: (id: String, expiry: TimeInterval)?
    private var offersSurfaces = false
    // The integration test supplies an offscreen window without taking focus.
    var makeDisplayWindow: () -> NSWindow = { RemoteWindows.makeWindow(size: NSSize(width: 960, height: 540)) }
    // A retry keeps the local shells only. Never persist an automatic layout
    // or re-open a window that was closed while the transport was offline.
    private struct Retry {
        let workspace: String
        let entries: [UInt32: WorkspaceEntry]
        let live: Bool
        var verified = false
        var catalog: WindowList?
    }
    private var retry: Retry?
    private var applyingLayout = false
    private var displayPanel: NSPanel?
    private var extraWindows: [UInt32: NSWindow] = [:]
    private var slotLimit = 2
    private var extraSpecs: [UInt32: MacSurface] = [:]
    // Only a decoded frame confirms a configuration. Consume the previous
    // configuration on failure so an unavailable display cannot retry forever.
    private var confirmedDisplays: [UInt32: (spec: MacSurface, fit: Bool)] = [:]
    private var fittedDisplays = Set<UInt32>()
    private var pendingFit = [UInt32: Task<Void, Never>]()
    private var backgroundLive = false
    private var unavailable = Set<UInt64>()
    private var fileSupport = 0
    private var permitsLiveCopy = false
    private var liveCopyArmed = false
    private var armedUntil = 0.0
    @objc private func armLiveCopy() {
        guard permitsLiveCopy, !suspended else { return }
        let note = NSAlert()
        note.messageText = "30초 안에 다음 파일 드래그 한 번에만 실시간 복사를 허용할까요?"
        note.informativeText = "Option을 누른 채 원격 화면에 들어가면 일반 파일을 즉시 Studio에 복사합니다. 드래그를 취소해도 이미 보낸 사본은 남습니다. 놓는 위치의 앱이 복사를 거절할 수 있습니다."
        note.addButton(withTitle:"한 번 허용")
        note.addButton(withTitle:"취소")
        let owner = session
        let approved = note.runModal() == .alertFirstButtonReturn
        liveCopyArmed = approved && owner === session && permitsLiveCopy && !suspended
        armedUntil = ProcessInfo.processInfo.systemUptime + 30
    }
    private func wireDrag(_ picture: PictureView?, _ source: StreamSource) {
        picture?.beginLiveCopy = { [weak self] urls, at in
            guard let self, let session, permitsLiveCopy, liveCopyArmed, ProcessInfo.processInfo.systemUptime < armedUntil, !suspended, active == source, !urls.isEmpty else { return nil }
            liveCopyArmed = false
            let id = UInt32.random(in: 1...UInt32.max)
            session.liveDrop(MacDrag("begin",id:id,source:source,point:at), files:urls)
            return { [weak session] op, at in session?.liveDrop(MacDrag(op,id:id,source:source,point:at)) }
        }
    }
    private var gestures = false
    private var swipes = false
    private var clipboard = false
    private var clipboardImages = false
    let copies = ViewerClipboard()
    private let mirrored = StudioMenus()
    private var mirrorEnabled: Bool { UserDefaults.standard.bool(forKey: "SillTopMenu") }
    @objc private func toggleTop() {
        UserDefaults.standard.set(!mirrorEnabled, forKey: "SillTopMenu")
        if mirrorEnabled { fetchRoot() } else { mirrored.clear() }
    }
    private var cursor = MenuCursor()
    private var menuToken = 0
    var hostOptions: HostSettingsState? {
        didSet {
            guard retry != nil, let hostOptions else { return }
            guard hostOptions.sessionPaired == true else { clear(); return }
            if let list = retry?.catalog { update(list) }
        }
    }
    private var readPriorSession = false
    private var workspaceID: String? {
        didSet { if oldValue != workspaceID { readPriorSession = false } }
    }
    private var screenKey = ""
    private var policies = [String: Bool]()
    private var supportsPriority = false
    private var offersVideo = false
    var received: StudioColor?
    private var decoderFallback: StudioColor?
    private var supportsFeedback = false
    private var observesQoE = false
    private var qoe = false
    private var reuse = false
    @objc private func toggleQoE() {
        qoe.toggle()
        session?.feedback(qoe: qoe, cache: reuse)
    }
    @objc private func toggleCache() {
        reuse.toggle()
        session?.feedback(qoe: qoe, cache: reuse)
    }
    private var ack = false
    @objc private func toggleAck() {
        ack.toggle()
        session?.frameControl(ack)
    }
    private var text = false

    @objc private func toggleText() {
        guard selected == .c444 else { return }
        text.toggle()
        session?.progressive(text)
    }
    private var selected = StudioColor.c444
    private var displayColors = [UInt32: StudioColor]()

    @objc private func chooseHEVC(_ item: NSMenuItem) {
        guard !suspended, offersVideo, StudioColor.allCases.indices.contains(item.tag) else { return }
        decoderFallback = nil
        selected = StudioColor.allCases[item.tag]
        session?.color(selected)
    }
    private var supportsResize = false
    private var geometry: [UInt32: WindowGeometry] = [:]
    private var resizeJobs: [UInt32: DispatchWorkItem] = [:]
    private var applying = Set<UInt32>()
    private var icon: NSStatusItem?
    private var items: [WindowInfo] = []
    private var active: StreamSource = .none
    private var canSwitch = false
    private(set) var open: [UInt32: NSWindow] = [:]
    private var nextOrigin: NSPoint?
    private var suspended = true
    private var lastPick: StreamSource = .none

    func install(on bar: NSMenu) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "Sill windows")
        item.button?.toolTip = "Sill · Studio windows"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        icon = item
        mirrored.bar = bar
        mirrored.action = { [weak self] request, press in
            guard let self, self.mirrorEnabled, !self.suspended else { return }
            self.session?.menu(request, press: press)
        }
        let fallback = NSMenu(title: "Studio")
        fallback.delegate = self
        bar.addItem(withTitle: "Studio", action: nil, keyEquivalent: "").submenu = fallback
    }

    private(set) var loginPanel: LoginTimingPanel?
    private var desktopAvailable = false

    @objc func showLoginTiming() {
        guard desktopAvailable, let session else { return }
        if let loginPanel { loginPanel.orderFront(nil); return }
        let panel = LoginTimingPanel()
        loginPanel = panel
        panel.delegate = self
        panel.orderFront(nil)
        session.observeLogin { [weak self, weak panel, weak session] phase, value in
            guard let self, let panel, self.loginPanel === panel, self.session === session else { return }
            if phase == .unavailable { panel.close() } else { panel.update(phase, value) }
        }
    }

    private(set) var diagnosticPanel: DiagnosticPanel?

    @objc func showDiagnostics() {
        guard !suspended, let session else { return }
        if let diagnosticPanel {
            diagnosticPanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = DiagnosticPanel()
        diagnosticPanel = panel
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        session.diagnose { [weak self, weak panel, weak session] result in
            guard let self, let panel, self.diagnosticPanel === panel, self.session === session else { return }
            panel.update(self.suspended ? nil : result)
        }
    }

    private let windowMenus = NSHashTable<NSMenu>.weakObjects()

    func menuNeedsUpdate(_ menu: NSMenu) {
        windowMenus.add(menu)
        menu.removeAllItems()
        menu.autoenablesItems = false
        let home = menu.addItem(withTitle: "Desktop", action: #selector(showDesktop), keyEquivalent: "")
        home.target = self
        home.state = active == .desktop ? .on : .off
        func group(_ title: String, labels: [String], selected: Int, action: Selector, enabled: Bool) {
            let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let choices = NSMenu(title: title)
            choices.autoenablesItems = false
            for (index, name) in labels.enumerated() {
                let item = choices.addItem(withTitle: name, action: action, keyEquivalent: "")
                item.tag = index
                item.target = self
                item.isEnabled = enabled
                item.state = selected == index ? .on : .off
            }
            parent.submenu = choices
        }
        if offersVideo && !suspended {
            group("HEVC 색상", labels: StudioColor.allCases.map(\.label),
                  selected: StudioColor.allCases.firstIndex(of: selected) ?? 0, action: #selector(chooseHEVC(_:)), enabled: true)
            let advanced = NSMenu(title: "고급 전송 설정")
            advanced.autoenablesItems = false
            menu.addItem(withTitle: advanced.title, action: nil, keyEquivalent: "").submenu = advanced
            let receipt = advanced.addItem(withTitle: "Frame ACK · 수신 기반 송신 제어", action: #selector(toggleAck), keyEquivalent: "")
            receipt.target = self
            receipt.state = ack ? .on : .off
            let detail = advanced.addItem(withTitle: "Progressive Text · 4:4:4 8-bit", action: #selector(toggleText), keyEquivalent: "")
            detail.target = self
            detail.isEnabled = selected == .c444 && decoderFallback == nil
            detail.state = text && detail.isEnabled ? .on : .off
            if observesQoE {
                let report = advanced.addItem(withTitle: "QoE ACK · 렌더러 통계 기록", action: #selector(toggleQoE), keyEquivalent: "")
                report.target = self
                report.isEnabled = ack
                report.state = qoe && ack ? .on : .off
                report.toolTip = "Frame ACK를 켜면 사용할 수 있습니다. 송신 속도는 변경하지 않습니다."
            }
            if supportsFeedback {
                let cache = advanced.addItem(withTitle: "그래픽 캐시 · 반복 텍스트 영역", action: #selector(toggleCache), keyEquivalent: "")
                cache.target = self
                cache.isEnabled = text && detail.isEnabled
                cache.state = cache.isEnabled && reuse ? .on : .off
            }
            let status = "HEVC 요청 · " + (decoderFallback == selected ? StudioColor.c420.label : selected.label) + "   /   수신 · " + (received?.label ?? "확인 중")
            advanced.insertItem(withTitle: status, action: nil, keyEquivalent: "", at: 0).isEnabled = false
            advanced.insertItem(.separator(), at: 1)
        }
        // A menu selection is a preference. Report the stream independently,
        // even when an older host has no format negotiation.
        if !suspended, offersVideo, decoderFallback == selected {
            let line = "이 Mac에서 " + selected.label + " 디코딩 미지원 · 4:2:0 요청 · 수신 " + (received?.label ?? "확인 중")
            menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        } else if !suspended, let received, !offersVideo || received != selected {
            let reason = offersVideo ? "요청 " + selected.label : "Host에서 색상 선택 미지원"
            let status = "HEVC 수신 · " + received.label + "   /   " + reason
            menu.addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false
        }
        if !suspended, active == .desktop, let target = requestedDesktop?() {
            let pixels = mainPicture?.frameSize ?? .zero
            let actual = pixels == .zero ? "확인 중" : "\(Int(pixels.width))×\(Int(pixels.height))"
            let label = "요청 \(Int(target.width))×\(Int(target.height))   /   수신 " + actual
            menu.addItem(withTitle: label, action: nil, keyEquivalent: "").isEnabled = false
        }
        group("주 화면 전송", labels: ["해상도 우선", "FPS 우선"], selected: motion ? 1 : 0,
              action: #selector(priority(_:)), enabled: supportsPriority && !suspended)
        group("한영 전환 단축키", labels: ["MacBook 설정 따르기", "⌃ Space", "⌃⌥ Space", "전달 끄기"],
              selected: InputBinding.selection, action: #selector(binding(_:)), enabled: true)
        let input = menu.addItem(withTitle: "Studio 입력 소스 전환", action: #selector(changeInput), keyEquivalent: "")
        input.target = self
        input.isEnabled = canSwitch && !suspended
        if !suspended, session != nil {
            let item = menu.addItem(withTitle: "연결 진단…", action: #selector(showDiagnostics), keyEquivalent: "")
            item.target = self
        }
        if desktopAvailable, session != nil {
            let item = menu.addItem(withTitle: "로그인 반응 측정…", action: #selector(showLoginTiming), keyEquivalent: "")
            item.target = self
        }
        addServices(menu)
        if !suspended && !supportsResize {
            menu.addItem(withTitle: "창 크기 · Studio → MacBook만 가능", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        if suspended || items.isEmpty {
            menu.addItem(withTitle: suspended ? "Windows unavailable" : "No windows", action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        let groups = Dictionary(grouping: items.filter { !$0.bundleID.isEmpty }, by: \.bundleID)
        for id in groups.keys.sorted() {
            guard let group = groups[id], group.count > 1, let app = group.first else { continue }
            let action = menu.addItem(withTitle: "\(app.appName) · 창 \(group.count)개 모두 열기",
                                      action: #selector(openGroup(_:)), keyEquivalent: "")
            action.target = self
            action.representedObject = id
        }
        for item in items.sorted(by: { name($0).localizedStandardCompare(name($1)) == .orderedAscending }) {
            let row = menu.addItem(withTitle: name(item), action: #selector(pick(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = NSNumber(value: item.id)
            row.state = active == .window(item.id) ? .on : (open[item.id] == nil ? .off : .mixed)
        }
    }

    @objc private func priority(_ sender: NSMenuItem) {
        motion = sender.tag == 1
        if screenKey.isEmpty { UserDefaults.standard.set(motion, forKey: "PreferMotion") }
        else {
            policies[screenKey] = motion
            if let workspaceID { UserDefaults.standard.set(policies, forKey: workspaceID + ".quality") }
        }
        session?.setMotion(motion)
    }

    @objc private func binding(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: InputBinding.preference)
        mainPicture?.refreshShortcut()
        for window in Array(open.values) + Array(extraWindows.values) {
            (window.contentView as? PictureView)?.refreshShortcut()
        }
    }

    @objc private func changeInput() {
        if let window = extraWindows.values.first(where: { $0.isKeyWindow }) {
            (window.contentView as? PictureView)?.switchInput()
            return
        }
        if case .window(let id) = active {
            (open[id]?.contentView as? PictureView)?.switchInput()
        } else if active == .desktop { mainPicture?.switchInput() }
    }

    private func name(_ item: WindowInfo) -> String {
        item.title.isEmpty || item.title == item.appName ? item.appName : "\(item.appName) — \(item.title)"
    }

    @objc private func pick(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? NSNumber { show(id.uint32Value) }
    }

    @objc private func showDesktop() {
        NSApp.activate(ignoringOtherApps: true)
        desktop?()
    }

    func update(_ list: WindowList) {
        if list.offConsole == true { clear(); return }
        if list.locked == true {
            clear(lockedDesktop: list.active == .desktop)
            return
        }
        desktopAvailable = list.active == .desktop
        if !desktopAvailable { loginPanel?.close() }
        let resuming = retry != nil
        if let pending = retry {
            guard pending.verified, hostOptions?.sessionPaired == true else {
                retry?.catalog = list
                return
            }
            retry = nil
            readPriorSession = true
            backgroundLive = pending.live
            // Match once against the new catalog. No title-only fallback.
            for (id, window) in open {
                guard let info = list.windows.first(where: { $0.id == id }),
                      pending.entries[id]?.stillOpen(info) == true,
                      let picture = window.contentView as? PictureView else {
                    window.close()
                    continue
                }
                geometry[id] = WindowGeometry(host: CGSize(width: info.width, height: info.height))
                session?.attach(VideoSink(renderer: picture.video.sampleBufferRenderer), to: id)
            }
            for (slot, window) in extraWindows where Int(slot) > MacSurface.supportedSlots(list.macSurfaceSlots) {
                window.close()
            }
        }
        let changed = suspended || active != list.active
        if changed { cursor = MenuCursor(); mirrored.clear(); received = nil }
        suspended = false
        gestures = (list.gestures ?? 0) >= TrackpadGesture.generation
        clipboard = (list.clipboard ?? 0) >= 1
        clipboardImages = (list.clipboard ?? 0) >= ClipboardPolicy.imageGeneration
        if !clipboard { copies.reset() }
        else if !clipboardImages, copies.sharingImages, let session {
            copies.set(session, send: copies.sending, receive: copies.receiving, images: false)
        }
        let key = "display-\(list.desktopDisplay ?? 1)"
        if screenKey != key {
            screenKey = key
            applyPolicy()
        }
        offersSurfaces = list.macSurfaces == true
        let slots = MacSurface.supportedSlots(list.macSurfaceSlots)
        if slots != slotLimit {
            slotLimit = slots
            refreshPanel()
        }
        if !offersSurfaces { discardDisplays(); refreshPanel() }
        defer { syncDock(); syncSurfaces() }
        active = list.active
        if changed && mirrorEnabled { fetchRoot() }
        supportsResize = list.macWindowResize == true
        supportsPriority = list.macStreamPriority == true
        offersVideo = list.macVideoLab == 1
        supportsFeedback = list.macFeedback == true
        observesQoE = list.acceptsMacRequest(.macQoE, version: 1)
        fileSupport = list.files ?? 0
        permitsLiveCopy = list.macFileDrag == true
        if !permitsLiveCopy || suspended { liveCopyArmed = false }
        wireDrag(mainPicture,.desktop)
        for (id,w) in open { wireDrag(w.contentView as? PictureView,.window(id)) }
        items = list.windows
        mainPicture?.dropFiles = dropAction(.desktop)
        for (id, window) in open { (window.contentView as? PictureView)?.dropFiles = dropAction(.window(id)) }
        restoreOpenWindows()
        if let pending = awaitingApp {
            if ProcessInfo.processInfo.systemUptime > pending.expiry {
                awaitingApp = nil
            } else if allowLaunch, let window = items.first(where: { $0.bundleID == pending.id }) {
                awaitingApp = nil
                show(window.id)
            }
        }
        canSwitch = InputSource.macTakes(list.inputSource)
        for (slot, window) in extraWindows {
            guard let picture = window.contentView as? PictureView else { continue }
            if resuming {
                session?.attachDisplay(VideoSink(renderer: picture.video.sampleBufferRenderer), slot: slot)
                fitExtra(window)
            }
            let enabled = canSwitch && picture.frameSize != .zero
            if picture.canSwitchInput != enabled { picture.canSwitchInput = enabled }
        }
        for (id, window) in open {
            guard let info = items.first(where: { $0.id == id }) else { window.close(); continue }
            window.title = name(info)
            let size = CGSize(width: info.width, height: info.height)
            if !window.inLiveResize, !window.styleMask.contains(.fullScreen),
               let actual = geometry[id]?.receive(size, now: ProcessInfo.processInfo.systemUptime) {
                followHost(id, window, actual)
            }
            if let picture = window.contentView as? PictureView {
                picture.canSwitchInput = canSwitch && !picture.awaitingDisplay
            }
            if resuming && window.isKeyWindow { focus(.window(id)) }
        }
    }

    func discardDisplays() {
        for window in Array(extraWindows.values) { window.close() }
    }

    // Only transport retries within this pinned session retain local display
    // windows. A user close while offline removes that slot from the next request.
    func clear(retrying: Bool = false, lockedDesktop: Bool = false) {
        desktopAvailable = lockedDesktop
        if !lockedDesktop { loginPanel?.close() }
        suspended = true
        diagnosticPanel?.update(nil)
        if !retrying { diagnosticPanel?.close() }
        // The status item and the Studio menu retain titles between openings.
        for menu in windowMenus.allObjects {
            menu.cancelTrackingWithoutAnimation()
            menu.removeAllItems()
        }
        confirmedDisplays.removeAll()
        displayColors.removeAll()
        received = nil
        fileSupport = 0
        liveCopyArmed = false
        permitsLiveCopy = false
        mainPicture?.dropFiles = nil
        mirrored.clear()
        updatePill()
        offersSurfaces = false
        refreshPanel()
        canSwitch = false
        if retrying, let workspaceID, !open.isEmpty || !extraWindows.isEmpty {
            if retry == nil {
                var entries = [UInt32: WorkspaceEntry]()
                for info in items {
                    guard let window = open[info.id], let screen = window.screen ?? NSScreen.main else { continue }
                    entries[info.id] = WorkspaceEntry(window: info, frame: window.frame,
                        in: screen.visibleFrame, screen: 0, minimized: window.isMiniaturized)
                }
                retry = Retry(workspace: workspaceID, entries: entries, live: backgroundLive)
            }
            retry?.catalog = nil
            retry?.verified = false
            hostOptions = nil
            for (id, window) in open {
                resizeJobs.removeValue(forKey: id)?.cancel()
                geometry[id] = nil
                window.title = ""
                let picture = window.contentView as? PictureView
                picture?.dropFiles = nil
                picture?.awaitDisplay(newConnection: true)
            }
            for task in pendingFit.values { task.cancel() }
            pendingFit.removeAll()
            for window in extraWindows.values {
                (window.contentView as? PictureView)?.awaitDisplay(newConnection: true)
            }
        } else {
            retry = nil
            discardDisplays()
        }
        unavailable.removeAll()
        backgroundLive = false
        dock?.quitAll()
        cancelLaunch()
        cursor = MenuCursor()
        copies.reset()
        clipboardImages = false
        swipes = false
        gestures = false
        clipboard = false
        screenKey = ""
        items = []
        active = .none
        lastPick = .none
        if retry == nil {
            for window in Array(open.values) { window.close() }
            open.removeAll()
        }
    }

    // Keep the accessibility and Window menu title, but draw no second title
    // above the remote app. AppKit retains its traffic lights and sharing badge.
    static func makeWindow(size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        return window
    }

    var makeAppWindow: (NSSize) -> NSWindow = { RemoteWindows.makeWindow(size: $0) }
    var activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }

    func show(_ id: UInt32) {
        guard !suspended, let info = items.first(where: { $0.id == id }) else { return }
        activate()
        if let existing = open[id] {
            existing.deminiaturize(nil)
            existing.makeKeyAndOrderFront(nil)
            focus(.window(id))
            return
        }
        let frame = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 850)).insetBy(dx: 35, dy: 35)
        let w = CGFloat(max(240, info.width)), h = CGFloat(max(160, info.height))
        let scale = min(1, frame.width / w, frame.height / h)
        let window = makeAppWindow(NSSize(width: w * scale, height: h * scale))
        window.title = name(info)
        window.delegate = self
        let picture = PictureView(frame: .zero)
        window.contentView = picture
        bindShortcuts(picture)
        picture.canSwitchInput = canSwitch
        picture.dropFiles = dropAction(.window(id))
        wireDrag(picture,.window(id))
        picture.send = { [weak self, weak picture] event in
            guard let self, !self.suspended, let picture, !picture.awaitingDisplay,
                  self.open[id]?.contentView === picture else { return }
            self.session?.input(event, from: .window(id))
        }
        session?.attach(VideoSink(renderer: picture.video.sampleBufferRenderer), to: id)
        open[id] = window
        unavailable.remove(UInt64(id))
        geometry[id] = WindowGeometry(host: CGSize(width: info.width, height: info.height))
        nextOrigin = window.cascadeTopLeft(from: nextOrigin ?? NSPoint(x: frame.minX, y: frame.maxY))
        window.makeFirstResponder(picture)
        window.makeKeyAndOrderFront(nil)
        focus(.window(id))
        syncSurfaces()
    }

    func focus(_ source: StreamSource) {
        guard !suspended else { return }
        if lastPick != source || active != source {
            lastPick = source
            session?.select(source)
        }
    }

    func receiving(_ id: UInt32, width: Int, height: Int) {
        guard !suspended, width > 0, height > 0,
              let picture = open[id]?.contentView as? PictureView else { return }
        picture.displayReady(CGSize(width: width, height: height), inputSource: canSwitch)
    }

    private func followHost(_ id: UInt32, _ window: NSWindow, _ size: CGSize) {
        guard size.width > 0, size.height > 0, let screen = window.screen else { return }
        let room = screen.visibleFrame
        let factor = min(1, room.width / size.width, room.height / size.height)
        let target = NSSize(width: floor(size.width * factor), height: floor(size.height * factor))
        guard target != window.frame.size else { return }
        let old = window.frame
        let x = min(max(old.minX, room.minX), room.maxX - target.width)
        let y = min(max(old.maxY - target.height, room.minY), room.maxY - target.height)
        applying.insert(id)
        defer { applying.remove(id) }
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: target), display: true)
    }

    func windowDidEndLiveResize(_ notification: Notification) { windowDidResize(notification) }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        if let window = notification.object as? NSWindow { fitExtra(window) }
    }

    private func fitExtra(_ window: NSWindow, explicit: Bool = false) {
        guard let slot = extraWindows.first(where: { $0.value === window })?.key,
              fittedDisplays.contains(slot) else { return }
        pendingFit.removeValue(forKey: slot)?.cancel()
        guard !window.inLiveResize else { return }
        // A menu choice already has settled bounds. Only coalesce resize notifications.
        let apply = { [weak self, weak window] in
            guard let self, let window, self.extraWindows[slot] === window, self.fittedDisplays.contains(slot),
                  !self.suspended, !window.inLiveResize, let view = window.contentView,
                  let current = self.extraSpecs[slot], let fit = current.fitted(to: view.convertToBacking(view.bounds).size),
                  fit != current else { return }
            self.extraSpecs[slot] = fit
            self.refreshPanel()
            self.syncSurfaces()
        }
        if explicit {
            apply()
        } else {
            pendingFit[slot] = Task {
                do { try await Task.sleep(nanoseconds: 260_000_000) } catch { return }
                apply()
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        if pillEnabled { pill.place() }
        if let window = notification.object as? NSWindow { fitExtra(window) }
        guard supportsResize, !suspended, let window = notification.object as? NSWindow,
              !window.inLiveResize, !window.styleMask.contains(.fullScreen), window.isKeyWindow,
              let id = open.first(where: { $0.value === window })?.key, !applying.contains(id),
              let size = window.contentView?.bounds.size else { return }
        resizeJobs.removeValue(forKey: id)?.cancel()
        guard geometry[id]?.request(size, now: ProcessInfo.processInfo.systemUptime) == true else { return }
        let job = DispatchWorkItem { [weak self, weak window] in
            guard let self, let window, self.open[id] === window, !window.inLiveResize,
                  !window.styleMask.contains(.fullScreen), window.isKeyWindow, self.active == .window(id),
                  self.geometry[id]?.pending == size else { return }
            self.session?.resizeWindow(id, points: size)
        }
        resizeJobs[id] = job
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: job)
        // An app can refuse or quantize a size without publishing any new window list.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self, weak window] in
            guard let self, let window, self.open[id] === window, !window.inLiveResize,
                  !window.styleMask.contains(.fullScreen), self.geometry[id]?.pending == size,
                  let current = self.items.first(where: { $0.id == id }),
                  let actual = self.geometry[id]?.receive(CGSize(width: current.width, height: current.height),
                                                          now: ProcessInfo.processInfo.systemUptime) else { return }
            self.followHost(id, window, actual)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if extraWindows.values.contains(where: { $0 === window }) {
            (window.contentView as? PictureView)?.refreshShortcut()
            return
        }
        guard let id = open.first(where: { $0.value === window })?.key else { return }
        syncDock()
        (window.contentView as? PictureView)?.refreshShortcut()
        focus(.window(id))
        updatePill()
    }

    func windowDidResignKey(_ notification: Notification) {
        updatePill()
        let picture = (notification.object as? NSWindow)?.contentView as? PictureView
        picture?.releaseInput()
        picture?.refreshShortcut()
    }

    func windowWillClose(_ notification: Notification) {
        if let panel = notification.object as? LoginTimingPanel, panel === loginPanel {
            panel.reset()
            loginPanel = nil
            session?.observeLogin(nil)
            return
        }
        if let panel = notification.object as? DiagnosticPanel, panel === diagnosticPanel {
            panel.update(nil)
            diagnosticPanel = nil
            session?.diagnose(nil)
            return
        }
        if let panel = notification.object as? NSPanel, panel === displayPanel {
            displayPanel = nil
            return
        }
        if let window = notification.object as? NSWindow, let slot = extraWindows.first(where: { $0.value === window })?.key {
            (window.contentView as? PictureView)?.releaseInput()
            pendingFit.removeValue(forKey: slot)?.cancel()
            fittedDisplays.remove(slot)
            extraWindows[slot] = nil
            extraSpecs[slot] = nil
            confirmedDisplays[slot] = nil
            displayColors[slot] = nil
            refreshPanel()
            session?.attachDisplay(nil, slot: slot)
            syncSurfaces()
            return
        }
        guard let window = notification.object as? NSWindow,
              let id = open.first(where: { $0.value === window })?.key else { return }
        (window.contentView as? PictureView)?.releaseInput()
        session?.attach(nil, to: id)
        resizeJobs.removeValue(forKey: id)?.cancel()
        geometry[id] = nil
        open[id] = nil
        syncDock()
        syncSurfaces()
        guard !suspended, lastPick == .window(id) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.suspended, self.lastPick == .window(id) else { return }
            if let next = self.open.first(where: { $0.value.isKeyWindow })?.key {
                self.focus(.window(next))
            } else {
                self.desktop?()
            }
        }
    }
}

/// The host is authoritative after the app applies a minimum or snaps to a grid.
/// Old catalog entries during the round trip must not undo a fresh local drag.
struct WindowGeometry {
    var host: CGSize
    private(set) var pending: CGSize?
    private(set) var until = 0.0

    mutating func request(_ size: CGSize, now: Double) -> Bool {
        pending = size == host ? nil : size
        until = now + 2.4
        return pending != nil
    }

    mutating func receive(_ size: CGSize, now: Double) -> CGSize? {
        guard size.width > 0, size.height > 0 else { return nil }
        if let pending {
            guard pending == size || now >= until else { return nil }
            self.pending = nil
        } else if size == host { return nil }
        host = size
        return size
    }
}

extension RemoteWindows {
    func receive(_ service: ViewerSession.Service) {
        switch service {
        case .decoderFallback(let mode): decoderFallback = mode
        case .displayColor(let spec, let mode):
            guard !suspended, offersSurfaces, let slot = spec.slot,
                  extraSpecs[slot] == spec, displayColors[slot] != mode else { return }
            displayColors[slot] = mode
            refreshPanel()
        case .surface(let spec, let size):
            guard !suspended, offersSurfaces else { return }
            if let slot = spec.slot {
                guard extraSpecs[slot] == spec else { return }
                if let size, size != CGSize(width: spec.width, height: spec.height) { return }
            }
            if let size {
                if let id = spec.window { receiving(id, width: Int(size.width), height: Int(size.height)) }
                if let slot = spec.slot, let picture = extraWindows[slot]?.contentView as? PictureView {
                    confirmedDisplays[slot] = (spec, fittedDisplays.contains(slot))
                    picture.displayReady(size, inputSource: canSwitch)
                }
            } else {
                if let slot = spec.slot, let previous = confirmedDisplays.removeValue(forKey: slot),
                   previous.spec != spec {
                    setFit(previous.fit, slot: slot)
                    extraSpecs[slot] = previous.spec
                    refreshPanel()
                    (extraWindows[slot]?.contentView as? PictureView)?.awaitDisplay()
                    syncSurfaces()
                    return
                }
                unavailable.insert(spec.key)
                if let slot = spec.slot { extraWindows[slot]?.close() }
                syncSurfaces()
                NSSound.beep()
            }
        case .applications(let apps):
            guard !suspended else { return }
            applications = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .workspace(let key):
            if let workspaceID, workspaceID != "Workspace." + key { clear() }
            workspaceID = "Workspace." + key
            if let pending = retry, pending.workspace == workspaceID {
                retry?.verified = true
                if let list = pending.catalog { update(list) }
            }
            restoreOpenWindows()
            policies = UserDefaults.standard.dictionary(forKey: "Workspace." + key + ".quality") as? [String: Bool] ?? [:]
            screenKey = ""
        case .menu(let menu):
            guard !suspended else { return }
            if mirrorEnabled { mirrored.update(menu) }
            cursor.accept(menu)
        case .clipboard(let text):
            if !suspended && clipboard { copies.receive(text: text) }
        case .clipboardImage(let image):
            if !suspended && clipboardImages { copies.receive(image: image) }
        }
    }

    private func applyPolicy() {
        motion = policies[screenKey] ?? UserDefaults.standard.bool(forKey: "PreferMotion")
        session?.setMotion(motion)
    }

    private func row(_ parent: NSMenu, _ label: String, _ action: Selector?, _ enabled: Bool = true,
             _ on: Bool = false) -> NSMenuItem {
        let item = parent.addItem(withTitle: label, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        item.state = on ? .on : .off
        return item
    }

    private func addDisplayChoices(to menu: NSMenu) {
        guard let next = (1...slotLimit).map(UInt32.init).first(where: { extraSpecs[$0] == nil }) else { return }
        for spec in Self.resolutions(slot: next) {
            row(menu, "＋ 가상 디스플레이 추가 · \(spec.width)×\(spec.height)", #selector(changeExtra(_:))).representedObject = spec
        }
    }

    private func displayChoices(_ slot: UInt32, _ current: MacSurface) -> NSMenu {
        let child = NSMenu()
        child.autoenablesItems = false
        let actual = displayColors[slot]?.label ?? "확인 중"
        child.addItem(withTitle: "수신 HEVC · " + actual, action: nil, keyEquivalent: "").isEnabled = false
        child.addItem(.separator())
        row(child, "Virtual Fit · 창 크기 자동 맞춤", #selector(fitDisplay(_:)), true,
            fittedDisplays.contains(slot)).tag = Int(slot)
        for var spec in Self.resolutions(slot: slot) {
            spec.motion = current.motion
            row(child, "\(spec.width)×\(spec.height)", #selector(changeExtra(_:)), true,
                !fittedDisplays.contains(slot) && spec == current).representedObject = spec
        }
        for motion in [false, true] {
            let checked = current.motion == motion
            var adjusted = current
            adjusted.motion = motion
            row(child, motion ? "FPS 우선" : "해상도 우선", #selector(changeMotion(_:)), true, checked).representedObject = adjusted
        }
        row(child, "화면 제거", #selector(removeExtra(_:))).tag = Int(slot)
        return child
    }

    @objc private func manageDisplays() {
        guard offersSurfaces, !suspended else { return }
        if displayPanel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 146),
                                styleMask: [.titled, .closable], backing: .buffered, defer: true)
            panel.delegate = self
            panel.title = "가상 디스플레이 관리"
            panel.isReleasedWhenClosed = false
            panel.center()
            displayPanel = panel
        }
        refreshPanel()
        displayPanel?.makeKeyAndOrderFront(nil)
    }

    private func refreshPanel() {
        guard let panel = displayPanel else { return }
        guard offersSurfaces, !suspended else {
            panel.close()
            displayPanel = nil
            return
        }
        let stack = displayPanelContent()
        let size = stack.fittingSize
        panel.setContentSize(NSSize(width: max(430, size.width + 40), height: size.height + 36))
        panel.contentView?.subviews = [stack]
        stack.frame = NSRect(origin: NSPoint(x: 20, y: 18), size: size)
    }

    // Both surfaces use the same selectors and slot limit. Only this session's
    // auxiliary windows appear here, never the primary or another Mac's screens.
    func displayPanelContent() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        let title = NSTextField(labelWithString: "이 연결의 보조 화면   \(extraSpecs.count) / \(slotLimit)")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        stack.addArrangedSubview(title)
        func control(_ title: String, menu: NSMenu) -> NSPopUpButton {
            let button = NSPopUpButton(frame: .zero, pullsDown: true)
            menu.insertItem(withTitle: title, action: nil, keyEquivalent: "", at: 0)
            button.menu = menu
            button.setAccessibilityLabel(title)
            return button
        }
        for slot in extraSpecs.keys.sorted() {
            guard let current = extraSpecs[slot] else { continue }
            let fit = fittedDisplays.contains(slot) ? "Fit · " : ""
            let policy = current.motion ? "FPS 우선" : "해상도 우선"
            let label = "화면 \(slot)   \(fit)\(current.width)×\(current.height) · \(policy)"
            stack.addArrangedSubview(control(label, menu: displayChoices(slot, current)))
        }
        let options = NSMenu()
        addDisplayChoices(to: options)
        if options.items.isEmpty {
            stack.addArrangedSubview(NSTextField(labelWithString: "Host에서 허용한 보조 화면 수에 도달했습니다."))
        } else {
            stack.addArrangedSubview(control("＋ 가상 디스플레이 추가", menu: options))
        }
        return stack
    }

    private func addServices(_ menu: NSMenu) {
        func submenu(_ label: String) -> NSMenu {
            let child = NSMenu(title: label)
            child.autoenablesItems = false
            menu.addItem(withTitle: label, action: nil, keyEquivalent: "").submenu = child
            return child
        }
        if offersSurfaces && !suspended {
            let controls = submenu("가상 디스플레이 및 배경 창")
            _ = row(controls, "보이는 배경 창 실시간 갱신", #selector(toggleBackground), true, backgroundLive)
            _ = row(controls, "가상 디스플레이 관리…", #selector(manageDisplays))
            addDisplayChoices(to: controls)
            for slot in extraSpecs.keys.sorted() {
                guard let current = extraSpecs[slot] else { continue }
                let label = "화면 \(slot) · \(current.width)×\(current.height)"
                controls.addItem(withTitle: label, action: nil, keyEquivalent: "").submenu = displayChoices(slot, current)
            }
        }
        if !suspended, let state = hostOptions, state.sessionPaired == true {
            let choices = submenu("전송 품질 · Studio")
            for rate in SettingsChoices.bitrate {
                row(choices, "\(rate / 1_000_000) Mbps", #selector(changeRate(_:)), true,
                    rate == state.settings.bitrate).tag = rate
            }
            if !SettingsChoices.bitrate.contains(state.settings.bitrate) {
                _ = row(choices, QualityPreset.title(forBitrate: state.settings.bitrate), nil, false, true)
            }
            choices.addItem(.separator())
            for fps in SettingsChoices.frameRates(offered: state.frameRates) {
                row(choices, "최대 \(fps) fps", #selector(changeFPS(_:)), true,
                    fps == state.settings.maxFPS).tag = fps
            }
            _ = row(choices, "인코딩 속도 우선", #selector(changeSpeed), true, state.settings.prioritizeSpeed)
            if let stream = state.stream {
                _ = row(choices, "현재 인코더 · \(stream.width)×\(stream.height) · \(stream.fps) fps · \(stream.mbps) Mbps", nil, false)
            }
        }
        let tools = submenu("Mac 연결 옵션")
        if fileSupport >= FilePolicy.gives {
            if permitsLiveCopy {
                _ = row(tools, "다음 Option 드래그 실시간 복사…", #selector(armLiveCopy), !suspended, liveCopyArmed)
            }
            _ = row(tools, "Studio에서 파일 가져오기…", #selector(pickFiles), !suspended)
        }
        _ = row(tools, "Studio 앱 메뉴를 상단에 표시", #selector(toggleTop), !suspended, mirrorEnabled)
        _ = row(tools, "시스템 단축키 전달 · ⌃⌥⌘Esc로 해제", #selector(toggleSystemShortcuts), !suspended, SystemKeyTap.shared.enabled)
        _ = row(tools, "포커스 창에 작은 조작 막대 표시", #selector(togglePill), true, pillEnabled)
        _ = row(tools, "현재 화면 다시 요청", #selector(refreshPicture), !suspended)
        _ = row(tools, "이 Mac에 다시 연결할 때 창 순서 복원", #selector(toggleRemember),
                !suspended && workspaceID != nil, remembers)
        let login = SMAppService.mainApp.status
        let startup = row(tools, "이 Mac 로그인 시 Viewer 시작", #selector(toggleStartup),
                          Bundle.main.bundleURL.pathExtension == "app", login == .enabled || login == .requiresApproval)
        if login == .requiresApproval { startup.toolTip = "시스템 설정의 로그인 항목에서 승인이 필요합니다." }
        _ = row(tools, "Studio에서 앱 실행 허용 · 이 연결만", #selector(toggleLaunch),
                !suspended && (allowLaunch || !applications.isEmpty), allowLaunch)
        if allowLaunch && !suspended {
            let apps = submenu("Studio 앱 열기")
            for app in applications {
                let item = row(apps, app.name, #selector(openApp(_:)))
                item.toolTip = app.bundleID
                item.representedObject = app.bundleID
            }
        }
        _ = row(tools, "열린 앱을 Dock에 표시", #selector(toggleDock), true, DockProxies.enabled)
        _ = row(tools, "소리 재생 · 켜면 다음 연결부터", #selector(toggleSound), true,
                UserDefaults.standard.bool(forKey: "PlayRemoteSound"))
        _ = row(tools, "클립보드 텍스트 한 번 보내기", #selector(sendText), clipboard)
        _ = row(tools, "이 Mac에서 복사한 텍스트 자동 전송", #selector(toggleTextSending), clipboard, copies.sending)
        _ = row(tools, "Studio에서 복사한 텍스트 받기", #selector(toggleTextReceipt), clipboard, copies.receiving)
        _ = row(tools, "클립보드 이미지 양방향 공유", #selector(toggleImages), clipboardImages, copies.sharingImages)
        if (copies.sending || copies.sharingImages) && !copies.automaticReadAllowed {
            _ = row(tools, "자동 전송은 macOS 붙여넣기 허용 필요", nil, false)
        }
        _ = row(tools, "트랙패드 쓸어넘기기 전달", #selector(toggleSwipes), gestures, swipes)
        let sendEnabled = canSendGesture
        for (index, name) in ["Mission Control", "App Exposé", "다음 Space", "이전 Space", "앱", "데스크탑 보기"].enumerated() {
            row(tools, name, #selector(sendGesture(_:)), sendEnabled).tag = index
        }
        guard !suspended else { return }
        let commands = submenu(cursor.heading.isEmpty ? "Studio 앱 메뉴" : "Studio 앱 메뉴 · " + cursor.heading)
        _ = row(commands, "상위 메뉴 불러오기", #selector(fetchRoot))
        for entry in cursor.entries.prefix(500) {
            if entry.separator == true { commands.addItem(.separator()); continue }
            guard let title = entry.title, let id = entry.id, let version = cursor.version else { continue }
            let branch = entry.submenu == true
            let item = row(commands, title + (branch ? "  ›" : ""), #selector(menuAction(_:)),
                           entry.enabled != false, !(entry.mark ?? "").isEmpty)
            item.representedObject = FetchMenu(version: version, id: id, title: title)
            item.tag = branch ? 1 : 0
        }
        let layouts = submenu("작업 공간")
        _ = row(layouts, "현재 배치 저장…", #selector(savePreset), workspaceID != nil)
        let layoutsByName = saved
        for key in layoutsByName.keys.sorted() {
            let count = layoutsByName[key]?.displays?.count ?? 0
            row(layouts, count > 0 ? "\(key) · 가상 화면 \(count)개 복원" : key, #selector(restorePreset(_:))).representedObject = key
        }
    }

    @objc private func fetchRoot() {
        menuToken += 1
        cursor = MenuCursor()
        session?.menu(FetchMenu(token: menuToken), press: false)
    }

    @objc private func menuAction(_ item: NSMenuItem) {
        guard !suspended, var request = item.representedObject as? FetchMenu, request.version == cursor.version else { return }
        menuToken += 1
        request.token = menuToken
        cursor.wait(for: menuToken)
        session?.menu(request, press: item.tag == 0)
    }

    @objc private func toggleSound() {
        let on = !UserDefaults.standard.bool(forKey: "PlayRemoteSound")
        UserDefaults.standard.set(on, forKey: "PlayRemoteSound")
        if !on { session?.muteSound() }
    }

    @objc private func sendText() {
        guard clipboard, !suspended, let text = NSPasteboard.general.string(forType: .string),
              TextTransfer.accepts(text) else { NSSound.beep(); return }
        session?.clipboard(text)
    }

    @objc private func toggleTextReceipt() {
        guard clipboard, !suspended, let session else { return }
        copies.set(session, send: copies.sending, receive: !copies.receiving, images: copies.sharingImages)
    }

    @objc private func toggleTextSending() {
        guard clipboard, !suspended, let session else { return }
        copies.set(session, send: !copies.sending, receive: copies.receiving, images: copies.sharingImages)
    }

    @objc private func toggleImages() {
        guard clipboardImages, !suspended, let session else { return }
        copies.set(session, send: copies.sending, receive: copies.receiving, images: !copies.sharingImages)
    }

    private func bindShortcuts(_ picture: PictureView) {
        picture.shortcutTarget = { [weak self, weak picture] in
            guard let self, let picture, !suspended, session != nil, hostOptions?.sessionPaired == true else { return false }
            if picture === mainPicture { return active == .desktop }
            if case .window(let id) = active, open[id]?.contentView === picture { return true }
            return extraWindows.values.contains { $0.contentView === picture }
        }
        picture.remoteSwipe = { [weak self] name in self?.swipe(name) ?? false }
    }

    private var canSendGesture: Bool {
        gestures && !suspended && (NSApp.keyWindow?.firstResponder as? PictureView)?.acceptsShortcuts == true
    }

    @objc private func toggleSwipes() { swipes.toggle() }
    private func swipe(_ name: String) -> Bool {
        guard swipes, gestures, !suspended else { return false }
        session?.gesture(name, from: active)
        return true
    }

    @objc private func sendGesture(_ sender: NSMenuItem) {
        guard canSendGesture, TrackpadGesture.names.indices.contains(sender.tag) else { return }
        session?.gesture(TrackpadGesture.names[sender.tag], from: active)
    }

    @objc private func toggleStartup() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled || service.status == .requiresApproval { try service.unregister() }
            else { try service.register() }
        } catch { NSAlert(error: error).runModal() }
    }

    func cancelLaunch() {
        applications.removeAll()
        awaitingApp = nil
        allowLaunch = false
        session?.enableAppLaunch(false)
    }

    @objc private func toggleLaunch() {
        guard !suspended, let session else { return }
        allowLaunch.toggle()
        awaitingApp = nil
        session.enableAppLaunch(allowLaunch)
    }

    @objc private func openApp(_ sender: NSMenuItem) {
        if let app = sender.representedObject as? String { openApplication(app) }
    }

    private func openApplication(_ app: String) {
        guard !suspended else { return }
        if let existing = items.first(where: { $0.bundleID == app }) {
            show(existing.id)
        } else if allowLaunch && applications.contains(where: { $0.bundleID == app }) {
            awaitingApp = (app, ProcessInfo.processInfo.systemUptime + 10)
            session?.launchApplication(app)
        }
    }

    @objc private func toggleDock() {
        DockProxies.enabled.toggle()
        syncDock()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { syncSurfaces() }
    func windowDidMiniaturize(_ notification: Notification) { syncDock(); syncSurfaces() }
    func windowDidDeminiaturize(_ notification: Notification) { syncDock(); syncSurfaces() }

    private func syncDock() {
        guard !suspended, DockProxies.enabled else { dock?.quitAll(); return }
        if dock == nil {
            let proxies = DockProxies()
            proxies.onFocus = { [weak self] app, id in
                guard let self, DockProxies.enabled, !self.suspended else { return }
                let targets = self.items.filter { $0.bundleID == app && self.open[$0.id] != nil }
                if let window = targets.first(where: { id == nil || $0.id == id }) { self.show(window.id) }
            }
            proxies.onLaunch = { [weak self] app in
                guard let self, DockProxies.enabled else { return }
                self.openApplication(app)
            }
            proxies.onClose = { [weak self] app in
                guard let self, !self.suspended, DockProxies.enabled else { return }
                for window in self.items where window.bundleID == app { self.open[window.id]?.close() }
            }
            dock = proxies
        }
        let visible = items.filter { !$0.bundleID.isEmpty && open[$0.id] != nil }
        let groups = Dictionary(grouping: visible, by: \.bundleID)
        dock?.sync(groups.mapValues { group in
            let app = group[0]
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            return DockProxies.AppWindows(name: app.appName, icon: icon, windows: group.map { info in
                let window = open[info.id]
                return DockProxies.Window(id: info.id, title: name(info), state:
                    window?.isMiniaturized == true ? .minimized : (window?.isKeyWindow == true ? .front : .other))
            })
        })
    }

    private var saved: [String: Workspace] {
        guard let workspaceID, let data = UserDefaults.standard.data(forKey: workspaceID) else { return [:] }
        return (try? JSONDecoder().decode([String: Workspace].self, from: data)) ?? [:]
    }

    @objc private func savePreset() {
        guard let key = workspaceID, !suspended else { return }
        let alert = NSAlert()
        alert.messageText = "작업 공간 이름"
        alert.informativeText = "같은 이름으로 저장하면 이전 배치를 바꿉니다."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, key == workspaceID, !suspended else { return }
        storeLayout(named: field.stringValue)
    }

    func storeLayout(named name: String) {
        guard let key = workspaceID, !suspended else { return }
        let label = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !label.isEmpty else { return }
        let entries = orderedEntries()
        var layouts = saved
        var preferences = policies
        if !screenKey.isEmpty { preferences[screenKey] = motion }
        var layout = Workspace(entries: entries, preferences: preferences, displays: extraSpecs.values.sorted { $0.key < $1.key })
        layout.fittedDisplays = fittedDisplays
        layout.placements = extraWindows.compactMapValues { window in
            guard let screen = window.screen else { return nil }
            return DisplayPlacement(frame: window.frame, in: screen.visibleFrame, screen: NSScreen.screens.firstIndex(of: screen) ?? 0)
        }
        layouts[label] = layout
        if let data = try? JSONEncoder().encode(layouts) { UserDefaults.standard.set(data, forKey: key) }
    }

    @objc private func restorePreset(_ item: NSMenuItem) {
        guard !suspended, let key = workspaceID, let label = item.representedObject as? String,
              let layout = saved[label] else { return }
        // One subscription for the finished layout. Intermediate window
        // placement and focus callbacks must not start unused encoders.
        applyingLayout = true
        defer { applyingLayout = false; syncSurfaces() }
        policies = layout.preferences
        UserDefaults.standard.set(policies, forKey: key + ".quality")
        applyPolicy()
        if offersSurfaces, let specs = layout.displays, MacSurface.valid(specs) {
            for spec in specs {
                guard let slot = spec.slot else { continue }
                setFit(layout.fittedDisplays?.contains(slot) == true, slot: slot)
                showExtra(spec)
                guard let window = extraWindows[slot] else { continue }
                if let place = layout.placements?[slot],
                   let screen = NSScreen.screens.indices.contains(place.screen) ? NSScreen.screens[place.screen] : NSScreen.main {
                    window.setFrame(place.frame(in: screen.visibleFrame), display: true)
                }
                fitExtra(window)
            }
        }
        place(layout.entries)
    }

    private func place(_ entries: [WorkspaceEntry]) {
        var restored = Set<UInt32>()
        for entry in entries {
            guard let id = entry.match(items), restored.insert(id).inserted,
                  let screen = NSScreen.screens.indices.contains(entry.screen) ? NSScreen.screens[entry.screen] : NSScreen.main else { continue }
            show(id)
            applying.insert(id)
            open[id]?.setFrame(entry.frame(in: screen.visibleFrame), display: true)
            applying.remove(id)
            if entry.minimized { open[id]?.miniaturize(nil) }
        }
    }
}

extension RemoteWindows {
    private static func resolutions(slot: UInt32) -> [MacSurface] {
        [(1920, 1080), (2560, 1440), (3840, 2160), (5120, 2880)].map {
            MacSurface(slot: slot, width: $0.0, height: $0.1)
        }
    }

    @objc private func toggleBackground() {
        backgroundLive.toggle()
        unavailable.removeAll()
        syncSurfaces()
    }

    @objc private func removeExtra(_ sender: NSMenuItem) {
        extraWindows[UInt32(sender.tag)]?.close()
    }

    @objc private func changeExtra(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? MacSurface, let slot = spec.slot else { return }
        setFit(false, slot: slot)
        showExtra(spec)
    }

    private func setFit(_ enabled: Bool, slot: UInt32) {
        pendingFit.removeValue(forKey: slot)?.cancel()
        if enabled { fittedDisplays.insert(slot) } else { fittedDisplays.remove(slot) }
    }

    @objc private func fitDisplay(_ sender: NSMenuItem) {
        let slot = UInt32(sender.tag)
        guard let window = extraWindows[slot] else { return }
        setFit(!fittedDisplays.contains(slot), slot: slot)
        fitExtra(window, explicit: true)
        rememberUnchangedMode(slot)
        refreshPanel()
    }

    @objc private func changeMotion(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? MacSurface, let slot = spec.slot,
              var current = extraSpecs[slot] else { return }
        current.motion = spec.motion
        showExtra(current)
    }

    // A fixed size and Fit can resolve to the same pixels. In that case
    // there is no stream change and no new confirmation to wait for.
    private func rememberUnchangedMode(_ slot: UInt32) {
        if let spec = extraSpecs[slot], confirmedDisplays[slot]?.spec == spec {
            confirmedDisplays[slot]?.fit = fittedDisplays.contains(slot)
        }
    }

    private func showExtra(_ spec: MacSurface) {
        guard !suspended, offersSurfaces, let slot = spec.slot, Int(slot) <= slotLimit, MacSurface.valid([spec]) else { return }
        unavailable.remove(spec.key)
        if extraSpecs[slot] != spec { displayColors[slot] = nil }
        extraSpecs[slot] = spec
        rememberUnchangedMode(slot)
        refreshPanel()
        if extraWindows[slot] == nil {
            let window = makeDisplayWindow()
            let picture = PictureView(frame: .zero)
            picture.send = { [weak self, weak picture] event in
                guard let self, !self.suspended, let picture, picture.frameSize != .zero,
                      self.extraWindows[slot]?.contentView === picture else { return }
                self.session?.surfaceInput(event, slot: slot)
            }
            bindShortcuts(picture)
            window.contentView = picture
            window.delegate = self
            window.title = "Sill · Display \(slot)"
            window.center()
            extraWindows[slot] = window
            session?.attachDisplay(VideoSink(renderer: picture.video.sampleBufferRenderer), slot: slot)
            window.makeFirstResponder(picture)
        }
        extraWindows[slot]?.makeKeyAndOrderFront(nil)
        syncSurfaces()
    }

    private func syncSurfaces() {
        guard offersSurfaces, !suspended, !applyingLayout else { return }
        func visible(_ w: NSWindow?) -> Bool {
            guard let w else { return false }
            return w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible)
        }
        var specs = extraSpecs.keys.sorted().compactMap { slot -> MacSurface? in
            guard var spec = extraSpecs[slot] else { return nil }
            spec.visible = visible(extraWindows[slot])
            return spec
        }
        if backgroundLive {
            for id in open.keys.sorted() where visible(open[id]) && active != .window(id) && !unavailable.contains(UInt64(id)) {
                if specs.count >= MacSurface.sideLimit { break }
                specs.append(MacSurface(window: id, width: 0, height: 0))
                if specs.count >= extraSpecs.count + 3 { break }
            }
        }
        session?.requestSurfaces(specs)
    }
}

extension RemoteWindows {
    @objc private func changeRate(_ sender: NSMenuItem) { if !suspended { session?.change(.rate(sender.tag)) } }
    @objc private func changeFPS(_ sender: NSMenuItem) { if !suspended { session?.change(.fps(sender.tag)) } }
    @objc private func changeSpeed() {
        if !suspended, let state = hostOptions { session?.change(.speed(!state.settings.prioritizeSpeed)) }
    }

    @objc private func openGroup(_ sender: NSMenuItem) {
        guard !suspended, let app = sender.representedObject as? String, !app.isEmpty else { return }
        for info in items.reversed() where info.bundleID == app { show(info.id) }
    }

    private func orderedEntries() -> [WorkspaceEntry] {
        let order = NSApp.orderedWindows.reversed().map(ObjectIdentifier.init)
        return items.sorted { a, b in
            @MainActor func rank(_ info: WindowInfo) -> Int {
                open[info.id].flatMap { order.firstIndex(of: ObjectIdentifier($0)) } ?? -1
            }
            return rank(a) < rank(b)
        }
            .compactMap { info -> WorkspaceEntry? in
                guard let window = open[info.id], let screen = window.screen else { return nil }
                return WorkspaceEntry(window: info, frame: window.frame, in: screen.visibleFrame,
                                      screen: NSScreen.screens.firstIndex(of: screen) ?? 0, minimized: window.isMiniaturized)
            }
    }

    private var remembers: Bool {
        guard let workspaceID else { return false }
        return UserDefaults.standard.bool(forKey: workspaceID + ".remember")
    }
    @objc private func toggleRemember() {
        guard !suspended, let workspaceID else { return }
        UserDefaults.standard.set(!remembers, forKey: workspaceID + ".remember")
        if !remembers { UserDefaults.standard.removeObject(forKey: workspaceID + ".last") }
    }
    // Store only the existing redacted workspace representation. Never create
    // virtual screens as a side effect of opening an app or reconnecting.
    func rememberOpenWindows() {
        guard !suspended, remembers, let workspaceID,
              let data = try? JSONEncoder().encode(orderedEntries()) else { return }
        UserDefaults.standard.set(data, forKey: workspaceID + ".last")
    }
    private func restoreOpenWindows() {
        guard !suspended, !readPriorSession, !items.isEmpty, let workspaceID else { return }
        readPriorSession = true
        guard remembers, let data = UserDefaults.standard.data(forKey: workspaceID + ".last"),
              let entries = try? JSONDecoder().decode([WorkspaceEntry].self, from: data) else { return }
        place(entries)
    }
}

extension RemoteWindows {
    @objc private func pickFiles() {
        guard let session, !suspended, fileSupport >= FilePolicy.gives else { return }
        let panel = NSOpenPanel()
        panel.prompt = "저장 위치 선택"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.begin { [weak self, weak session] result in
            guard let self, let session, !self.suspended, self.session === session,
                  result == .OK, let folder = panel.url else { return }
            session.pickFiles(into: folder)
        }
    }

    private func dropAction(_ source: StreamSource) -> (([URL], CGPoint) -> Void)? {
        guard !suspended, fileSupport >= FilePolicy.takes else { return nil }
        return { [weak self] urls, point in
            guard let self, !self.suspended, let session = self.session else { return }
            let confirm = NSAlert()
            confirm.messageText = "Studio로 파일 \(urls.count)개를 보낼까요?"
            confirm.informativeText = "현재 원격 화면의 해당 위치에 파일을 놓습니다."
            confirm.addButton(withTitle: "전송")
            confirm.addButton(withTitle: "취소")
            guard confirm.runModal() == .alertFirstButtonReturn, self.session === session, !self.suspended else { return }
            session.drop(urls, point: point, source: source)
        }
    }
}
