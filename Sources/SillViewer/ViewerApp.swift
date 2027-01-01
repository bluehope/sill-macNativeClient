import AppKit
import MacViewerKit
import StreamProtocol

@main
@MainActor
final class ViewerApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = ViewerApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    private let window = RemoteWindows.makeWindow(size: NSSize(width: 1120, height: 740))
    private let stage = PictureView(frame: .zero)
    private lazy var directory = MacDirectory(store: store)
    private var selectedAddress: Destination?
    private let host = NSTextField()
    private let port = NSTextField(string: Bundle.main.object(forInfoDictionaryKey: "SillNativePort") as? String ?? "")
    private let code = NSSecureTextField()
    private let connect = NSButton(title: "Connect", target: nil, action: nil)
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let stats = NSTextField(labelWithString: "")
    private let sources = NSPopUpButton()
    private let sizes = NSPopUpButton(frame: .zero, pullsDown: true)
    private var target: MacViewerKit.Picture.Size = .fit
    private var showingVirtual = false
    private var canNameDesktop = false
    private var pinItem: NSMenuItem?
    private let pin = NSButton()
    private var pendingSize: DispatchWorkItem?
    private var messageTimer: DispatchWorkItem?
    private let hostMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private var settings: HostSettingsState? { didSet { remoteWindows.hostOptions = settings } }
    private var virtualAvailable = false
    private let next = NSButton(title: "Next display", target: nil, action: nil)
    private let language = NSButton(title: "Switch input", target: nil, action: nil)
    private let fitControls = NSStackView()
    private let login = NSStackView()
    private let viewer = ViewerSurface()
    private let banner = NSTextField(labelWithString: "")
    private let store = PairingStore()
    private let remoteWindows = RemoteWindows()
    private var session: ViewerSession? { didSet { remoteWindows.session = session } }
    private var generation = 0
    private let verifyFit = CommandLine.arguments.contains("--verify-fit")
    private var checkStarted = false
    private var checkWindow = CommandLine.arguments.contains("--verify-window")
    private var lastReport = ""
    private func report(_ line: String) {
        guard verifyFit, line != lastReport else { return }
        lastReport = line
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private var selection: [StreamSource] = []
    private var resize: DispatchWorkItem?
    private var locked = false
    private var current: StreamSource = .none

    private var bench: VideoBench?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--video-bench"), isatty(STDIN_FILENO) == 0 {
            bench = VideoBench()
            bench?.run()
            return
        }
        menu()
        _ = prepareWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Only prefill a destination. Pairing and connection stay user actions.
        if let hint = ProcessInfo.processInfo.environment["SILL_VIEWER_HOST"],
           let destination = Destination(host: hint, port: port.stringValue) {
            host.stringValue = destination.host
            window.makeFirstResponder(code)
        }
        if CommandLine.arguments.contains("--pair-stdin"), isatty(STDIN_FILENO) == 0,
           let address = readLine(), let number = readLine(), let digits = readLine() {
            host.stringValue = address
            port.stringValue = number
            code.stringValue = digits
            toggle()
        }
    }

    func prepareWindow() -> NSWindow {
        window.title = "Sill Native 7547"
        window.minSize = NSSize(width: 800, height: 480)
        window.delegate = self
        window.center()
        let root = NSView()
        window.contentView = root
        setupForm()
        setupViewer()
        for view in [viewer, login, banner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            login.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            login.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            viewer.topAnchor.constraint(equalTo: root.topAnchor),
            viewer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            viewer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            viewer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            banner.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            banner.topAnchor.constraint(equalTo: root.topAnchor, constant: 64)
        ])
        displayForm("Connect to a paired Sill host by its hostname or IP address.")
        return window
    }

    private func menu() {
        let bar = NSMenu()
        func group(_ name: String) -> NSMenu {
            let menu = NSMenu(title: name)
            bar.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        group("Sill Native 7547").addItem(withTitle: "Quit Sill Native 7547",
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = group("Edit")
        for (title, key, action) in [("Cut", "x", #selector(NSText.cut(_:))), ("Copy", "c", #selector(NSText.copy(_:))),
                                     ("Paste", "v", #selector(NSText.paste(_:))), ("Select All", "a", #selector(NSText.selectAll(_:)))] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        let view = group("View")
        let show = view.addItem(withTitle: "Show Controls", action: #selector(showControls), keyEquivalent: "t")
        show.keyEquivalentModifierMask = [.control, .command]
        show.target = self
        pinItem = view.addItem(withTitle: "Keep Controls Visible", action: #selector(pinControls), keyEquivalent: "")
        pinItem?.target = self
        remoteWindows.install(on: bar)
        remoteWindows.mainPicture = stage
        remoteWindows.requestedDesktop = { [weak self] in
            guard let self, self.showingVirtual || self.pendingSize != nil,
                  let view = self.viewport(self.target) else { return nil }
            return CGSize(width: view.width * 2, height: view.height * 2)
        }
        remoteWindows.desktop = { [weak self] in
            guard let self else { return }
            self.window.deminiaturize(nil)
            self.window.makeKeyAndOrderFront(nil)
            self.remoteWindows.focus(.desktop)
        }
        let windows = group("Window")
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
                        keyEquivalent: "f").keyEquivalentModifierMask = [.command, .control]
        NSApp.mainMenu = bar
    }

    private func setupForm() {
        login.orientation = .vertical
        login.alignment = .leading
        login.spacing = 14
        let title = NSTextField(labelWithString: "Connect to a Mac")
        title.font = .systemFont(ofSize: 26, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString:
            "Enter the 12-digit code the first time. Leave it blank to use this viewer’s saved Keychain pairing.")
        hint.textColor = .secondaryLabelColor
        host.placeholderString = "studio.local or IP address"
        port.placeholderString = "Port"
        code.placeholderString = "Pairing code"
        host.setAccessibilityLabel("Host address")
        port.setAccessibilityLabel("Host port")
        code.setAccessibilityLabel("Pairing code")
        connect.target = self
        connect.action = #selector(toggle)
        connect.keyEquivalent = "\r"
        connect.bezelStyle = .rounded
        let row = NSStackView(views: [host, port])
        for field in [host, port, code] { field.controlSize = .large }
        let link = NSButton(title: "페어링 링크…", target: self, action: #selector(pairLink))
        directory.choose = { [weak self] row in
            self?.host.stringValue = row.host
            self?.port.stringValue = String(row.port)
            self?.code.stringValue = ""
        }
        directory.picker.widthAnchor.constraint(equalToConstant: 242).isActive = true
        let options = NSStackView(views: [directory.picker, directory.wireless])
        let forget = NSButton(title: "기기 지우기…", target: self, action: #selector(forgetMac))
        let controls = NSStackView(views: [connect, link, forget])
        for view in [title, notice, options, row, code, hint, controls] { login.addArrangedSubview(view) }
        for view in [row, code, hint, notice] { view.widthAnchor.constraint(equalToConstant: 408).isActive = true }
        port.widthAnchor.constraint(equalToConstant: 90).isActive = true
    }

    private func setupViewer() {
        fitControls.distribution = .fill
        fitControls.spacing = 7
        fitControls.alignment = .centerY
        fitControls.orientation = .horizontal
        fitControls.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        sources.target = self
        sources.action = #selector(selectSource)
        sources.setAccessibilityLabel("Remote source")
        sources.widthAnchor.constraint(equalToConstant: 146).isActive = true
        sizes.addItems(withTitles: ["Retina", "Current display · Retina capture"])
        for mode in MacViewerKit.Picture.Size.allCases { sizes.addItem(withTitle: mode.menuTitle) }
        sizes.autoenablesItems = false
        sizes.setAccessibilityLabel("Retina and virtual resolution")
        sizes.target = self
        sizes.action = #selector(chooseResolution)
        sizes.isEnabled = false
        next.target = self
        next.action = #selector(advance)
        language.target = self
        language.action = #selector(toggleInput)
        language.toolTip = "Switch between the host’s Latin and alternate input sources."
        let leave = NSButton(title: "Disconnect", target: self, action: #selector(disconnect))
        stats.setAccessibilityLabel("Received video")
        stats.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        stats.textColor = .secondaryLabelColor
        stats.lineBreakMode = .byTruncatingTail
        stats.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stats.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostMenu.addItems(withTitles: ["Host", "Retina capture", "Enable Virtual Desktop", "Show Virtual Desktop"])
        hostMenu.autoenablesItems = false
        hostMenu.target = self
        hostMenu.action = #selector(hostChoice)
        hostMenu.isEnabled = false
        for view in [sources, next, sizes, hostMenu, language, stats, leave] { fitControls.addArrangedSubview(view) }
        for (button, name, title) in [(next, "display.2", "Next display"),
                                      (language, "globe", "Switch input source")] {
            button.image = NSImage(systemSymbolName: name, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
        pin.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "Keep controls visible")
        pin.alternateImage = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Unpin controls")
        pin.setButtonType(.toggle)
        pin.bezelStyle = .accessoryBarAction
        pin.imagePosition = .imageOnly
        pin.setAccessibilityLabel("Keep controls visible")
        pin.toolTip = "Keep controls visible"
        pin.target = self
        pin.action = #selector(pinControls)
        fitControls.addArrangedSubview(pin)
        let close = NSButton(image: NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Hide controls")!,
                             target: self, action: #selector(hideControls))
        close.bezelStyle = .accessoryBarAction
        close.toolTip = "Hide controls. Hover at the top center or press ⌃⌘T to show them."
        fitControls.addArrangedSubview(close)
        viewer.install(stage, controls: fitControls)
        stage.changed = { [weak self] in self?.resized() }
        stage.send = { [weak self] in self?.session?.input($0) }
        banner.drawsBackground = true
        banner.backgroundColor = .windowBackgroundColor
    }

    private func displayForm(_ message: String) {
        messageTimer?.cancel()
        messageTimer = nil
        pendingSize?.cancel()
        pendingSize = nil
        viewer.collapse()
        viewer.isHidden = true
        banner.isHidden = true
        login.isHidden = false
        directory.reload()
        notice.stringValue = message
        connect.title = "Connect"
        for field in [host, port, code] { field.isEnabled = true }
        window.makeFirstResponder(host)
    }

    @objc private func forgetMac() {
        guard session == nil else { return }
        guard let address = Destination(host: host.stringValue, port: port.stringValue) else {
            notice.stringValue = "목록에서 Mac을 선택하거나 주소와 포트를 입력하세요."
            return
        }
        let alert = NSAlert()
        alert.messageText = "\(address.host) · \(address.port) 기록을 지울까요?"
        alert.informativeText = "이 Mac의 최근 연결과 해당 포트의 페어링 키를 삭제합니다. 다시 연결하려면 새 페어링이 필요합니다. Studio의 기기 목록은 유지됩니다."
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "지우기").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, session == nil else { return }
        do {
            try directory.forget(address)
            code.stringValue = ""
            directory.reload()
            notice.stringValue = "기록을 지웠습니다. 주변 Mac은 다시 표시될 수 있습니다."
        } catch {
            notice.stringValue = "페어링을 지우지 못해 최근 연결을 유지했습니다."
        }
    }

    @objc private func pairLink() {
        guard session == nil else { return }
        let ask = NSAlert()
        ask.messageText = "Studio의 페어링 링크 붙여넣기"
        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 26))
        ask.accessoryView = input
        ask.window.initialFirstResponder = input
        ask.addButton(withTitle: "주소 확인")
        ask.addButton(withTitle: "취소")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        let result = PairLink.parse(input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        input.stringValue = ""
        guard case .success(let link) = result, !link.addresses.isEmpty else {
            notice.stringValue = "유효한 Sill 링크와 접속 주소가 필요합니다."
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "연결할 주소를 확인하세요"
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
        picker.addItems(withTitles: link.addresses.map { "\($0.host) · \($0.port ?? link.port)" })
        confirm.accessoryView = picker
        confirm.addButton(withTitle: "페어링")
        confirm.addButton(withTitle: "취소")
        guard confirm.runModal() == .alertFirstButtonReturn, session == nil,
              link.addresses.indices.contains(picker.indexOfSelectedItem) else { return }
        let endpoint = link.addresses[picker.indexOfSelectedItem]
        host.stringValue = endpoint.host
        port.stringValue = String(endpoint.port ?? link.port)
        code.stringValue = ""
        begin(link)
    }
    @objc private func toggle() {
        if session != nil { disconnect(); return }
        begin(nil)
    }
    private func begin(_ link: PairLink?) {
        guard let address = Destination(host: host.stringValue, port: port.stringValue)
        else { notice.stringValue = "Enter a host and a port from 1 to 65535."; return }
        let digits = code.stringValue
        code.stringValue = ""
        generation += 1
        let token = generation
        for field in [host, port, code] { field.isEnabled = false }
        connect.title = "Cancel"
        notice.stringValue = "Opening a secure connection…"
        let client = ViewerSession(address: address, store: store, sink: stage.desktopSink(),
                                   initialFit: openingViewport()) {
            [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.receive(event)
            }
        }
        client.configureServices(sound: UserDefaults.standard.bool(forKey: "PlayRemoteSound")) { [weak self] service in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.remoteWindows.receive(service)
            }
        }
        session = client
        client.setMotion(remoteWindows.motion)
        directory.stop()
        selectedAddress = address
        client.start(code: digits, link: link, allowDirect: directory.direct)
    }

    @objc private func disconnect() {
        generation += 1
        resize?.cancel()
        stage.canSwitchInput = false
        stage.releaseInput()
        stage.frameSize = .zero
        remoteWindows.rememberOpenWindows()
        remoteWindows.clear()
        clearSources()
        session?.stop()
        session = nil
        settings = nil
        virtualAvailable = false
        target = .fit
        showingVirtual = false
        canNameDesktop = false
        hostMenu.isEnabled = false
        current = .none
        stats.stringValue = ""
        displayForm("Disconnected.")
    }

    func receive(_ event: ViewerSession.Event) {
        switch event {
        case .connecting: notice.stringValue = "Connecting…"
        case .paired: report("paired"); notice.stringValue = "Paired. Opening the desktop…"
        case .windowVideo(let id, let w, let h): remoteWindows.receiving(id, width: w, height: h)
        case .dragFile(let offer):
            if offer.source == .desktop { stage.receivedOffer(offer,from:session) }
            if case .window(let id) = offer.source {
                (remoteWindows.open[id]?.contentView as? PictureView)?.receivedOffer(offer,from:session)
            }
        case .desktopNotice(let message):
            pendingSize?.cancel()
            pendingSize = nil
            flash(message)
        case .retrying(let seconds):
            remoteWindows.clear(retrying: true)
            clearSources()
            messageTimer?.cancel()
            messageTimer = nil
            pendingSize?.cancel()
            pendingSize = nil
            settings = nil
            hostMenu.isEnabled = false
            for control in [language, next, sources, sizes] { control.isEnabled = false }
            stats.stringValue = ""
            stage.canSwitchInput = false
            stage.releaseInput()
            stage.frameSize = .zero
            let message = "Reconnecting in \(seconds) s…"
            notice.stringValue = message
            banner.stringValue = message
            banner.isHidden = !login.isHidden
        case .ready(let list):
            remoteWindows.update(list)
            if checkWindow, list.locked != true, list.offConsole != true,
               let fixture = list.windows.first(where: { $0.bundleID == "local.sill.geometryfixture" && $0.title == "Sill Geometry Test 7473" }) {
                checkWindow = false
                checkGeometry(fixture.id, canResize: list.macWindowResize == true, canPace: list.macStreamPriority == true)
            }
            if let selectedAddress { directory.remember(selectedAddress); self.selectedAddress = nil }
            let opening = viewer.isHidden
            login.isHidden = true
            viewer.isHidden = false
            let restricted = list.locked == true || list.offConsole == true
            if locked != restricted || current != list.active { stage.releaseInput() }
            locked = restricted
            current = list.active
            if locked || messageTimer == nil {
                banner.isHidden = !locked
                banner.stringValue = list.offConsole == true ? " Another session is active · View only " : (settings?.sessionPaired == true ? " Mac locked · Keyboard and mouse " : " Mac locked · View only ")
            }
            sources.isEnabled = !locked
            canNameDesktop = (list.desktopByName ?? 0) >= DesktopDisplays.byNameGeneration
            showingVirtual = current == .desktop && (list.desktopVirtual.map { list.desktopDisplay == $0 }
                ?? (settings?.virtualDesktopState?.shown == true))
            next.isEnabled = !locked && current == .desktop && (list.desktopDisplays ?? 0) > 1
            language.isEnabled = !locked && InputSource.macTakes(list.inputSource)
            stage.canSwitchInput = language.isEnabled
            virtualAvailable = list.desktopVirtual != nil &&
                (list.desktopByName ?? 0) >= DesktopDisplays.byNameGeneration
            updateHostMenu()
            updateSources(list)
            if opening {
                window.makeFirstResponder(stage)
                setControlsPinned(true)
                resized()
            }
        case .detail(let source, let patch):
            if case .window(let id) = source {
                (remoteWindows.open[id]?.contentView as? PictureView)?.showDetail(patch)
            } else if source == .desktop { stage.showDetail(patch) }
        case .color(let mode): remoteWindows.received = mode
        case .settings(let state):
            if state.sessionPaired != true {
                remoteWindows.discardDisplays()
                remoteWindows.copies.reset()
                remoteWindows.cancelLaunch()
            }
            settings = state
            if current == .desktop && !virtualAvailable { showingVirtual = state.virtualDesktopState?.shown == true }
            updateHostMenu()
        case .video(let w, let h, let fps, let rate):
            stage.frameSize = CGSize(width: w, height: h)
            if verifyFit {
                report("received \(w)x\(h) host=\(settings?.virtualDesktopState?.size ?? "-") shown=\(settings?.virtualDesktopState?.shown == true) locked=\(locked) windows=\(selection.count-1) renderer=\(stage.video.sampleBufferRenderer.status.rawValue)")
                if !checkStarted && current == .desktop && !locked && w > 0 && settings?.sessionPaired == true {
                    checkStarted = true
                    runFitCheck()
                }
            }
            let preset = scaleLabel(width: w, height: h)
            stats.stringValue = w == 0 ? "Waiting for video…" : "\(w)×\(h)\(preset) · \(fps) fps"
            stats.toolTip = String(format: "Received %d×%d · %d fps · %.1f Mbps", w, h, fps, rate)
            updateResolutionMenu()
        case .ended(let message):
            report("ended " + message)
            disconnect()
            notice.stringValue = message
        }
    }

    private func updateHostMenu() {
        updateResolutionMenu()
        hostMenu.isEnabled = !locked && settings?.sessionPaired == true
        guard let settings else { return }
        let virtual = settings.settings.virtualDesktop
        hostMenu.item(at: 1)?.state = settings.settings.captureScale >= 1.5 ? .on : .off
        hostMenu.item(at: 2)?.state = virtual == true ? .on : .off
        hostMenu.item(at: 2)?.isEnabled = virtual != nil &&
            (virtual == true || settings.virtualDesktopState?.available == true)
        hostMenu.item(at: 2)?.toolTip = settings.virtualDesktopState?.note
        hostMenu.item(at: 3)?.isEnabled = virtualAvailable
    }

    @objc private func hostChoice() {
        guard let settings else { return }
        let choice: ViewerSession.HostChoice
        pendingSize?.cancel()
        let instruction: String
        switch hostMenu.indexOfSelectedItem {
        case 1:
            let enable = settings.settings.captureScale < 1.5
            choice = .retina(enable)
            instruction = enable ? "Use Retina capture on the host?" : "Use standard capture on the host?"
        case 2:
            let enable = settings.settings.virtualDesktop != true
            choice = .virtualDesktop(enable)
            instruction = enable ? "Enable the host’s Virtual Desktop?" : "Turn off the host’s Virtual Desktop?"
        case 3:
            stage.releaseInput()
            session?.showVirtual()
            window.makeFirstResponder(stage)
            return
        default: return
        }
        let alert = NSAlert()
        alert.messageText = instruction
        alert.informativeText = "This can change the display or picture for other devices using this host. " +
            (settings.persistent ? "The host saves the setting." : "The setting lasts until this host quits.")
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        let token = generation
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, token == self.generation, answer == .alertFirstButtonReturn else { return }
            self.session?.change(choice)
            self.window.makeFirstResponder(self.stage)
        }
    }

    private func clearSources() {
        selection.removeAll()
        sources.removeAllItems()
        stage.showDetail(nil)
    }

    private func updateSources(_ list: WindowList) {
        guard list.locked != true, list.offConsole != true else { return clearSources() }
        var desktop = "Desktop"
        if let index = list.desktopDisplay, let count = list.desktopDisplays {
            desktop = (index == list.desktopVirtual ? "Virtual " : "Desktop ") + "\(index)/\(count)"
        }
        let names = [desktop] + list.windows.map { "\($0.appName) — \($0.title)" }
        let choices: [StreamSource] = [.desktop] + list.windows.map { .window($0.id) }
        if selection != choices || sources.itemTitles != names {
            selection = choices
            sources.removeAllItems()
            // Explicit items preserve different windows with the same title.
            for name in names { sources.menu?.addItem(withTitle: name, action: nil, keyEquivalent: "") }
        }
        sources.selectItem(at: 0)
    }

    @objc private func selectSource() {
        pendingSize?.cancel()
        guard selection.indices.contains(sources.indexOfSelectedItem) else { return }
        stage.releaseInput()
        let pick = selection[sources.indexOfSelectedItem]
        sources.selectItem(at: 0)
        if case .window(let id) = pick { remoteWindows.show(id) }
        else { remoteWindows.focus(.desktop); window.makeFirstResponder(stage) }
    }

    @objc private func advance() {
        pendingSize?.cancel()
        stage.releaseInput()
        session?.nextDisplay()
        window.makeFirstResponder(stage)
    }

    @objc private func toggleInput() {
        stage.switchInput()
        window.makeFirstResponder(stage)
    }

    @objc private func resized() {
        resize?.cancel()
        guard !viewer.isHidden, stage.bounds.width > 0, stage.bounds.height > 0 else { return }
        let job = DispatchWorkItem { [weak self] in
            guard let self, !self.window.inLiveResize, let request = self.viewport(self.target) else { return }
            self.report("viewport \(Int(request.width))x\(Int(request.height))")
            self.session?.fit(request)
        }
        resize = job
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(240), execute: job)
    }

    func openingViewport() -> Viewport? {
        guard !verifyFit, !checkWindow else { return nil }
        // The login form is still showing. Lay out the full-size video surface
        // now so the first request already uses the window's backing pixels.
        window.contentView?.layoutSubtreeIfNeeded()
        return viewport(.fit)
    }

    private func viewport(_ mode: MacViewerKit.Picture.Size) -> Viewport? {
        guard stage.bounds.width > 0, stage.bounds.height > 0 else { return nil }
        let screen = window.screen.map { s in
            ViewportScreen(pixelWidth: Int(s.frame.width * s.backingScaleFactor),
                           pixelHeight: Int(s.frame.height * s.backingScaleFactor),
                           scale: s.backingScaleFactor, phone: false, hz: s.maximumFramesPerSecond)
        }
        let pixels = stage.convertToBacking(stage.bounds).size
        return Picture.viewport(mode: mode, pixels: pixels, screen: screen, fps: 60)
    }

    // Local commissioning only, opt in at launch. No input, screenshot or window title is recorded.
    private func runFitCheck() {
        guard verifyFit, let screen = NSScreen.screens.max(by: { $0.frame.width < $1.frame.width }) else { return }
        let token = generation
        Task { @MainActor [weak self] in
            guard let self, self.generation == token else { return }
            if let request = self.viewport(.fit) { self.session?.useRetinaDesktop(request) }
            for (w, h) in [(1120, 740), (1600, 900), (2250, 1180), (1400, 850), (2438, 1317)] {
                guard token == self.generation, self.current == .desktop, !self.locked else { return }
                let region = screen.visibleFrame
                let wanted = NSSize(width: min(CGFloat(w), region.width), height: min(CGFloat(h), region.height - 38))
                let size = self.window.frameRect(forContentRect: NSRect(origin: .zero, size: wanted)).size
                let frame = NSRect(x: region.midX - size.width/2, y: region.midY - size.height/2,
                                   width: size.width, height: size.height).integral
                self.window.setFrame(frame, display: true)
                self.window.contentView?.layoutSubtreeIfNeeded()
                self.resized()
                self.report("set \(w)x\(h)")
                try? await Task.sleep(for: .seconds(5))
            }
            self.report("fit check complete")
        }
    }

    // Local smoke test only. No remote input, no titles or pairing data logged.
    private func checkGeometry(_ id: UInt32, canResize: Bool, canPace: Bool) {
        let token = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            func note(_ message: String) {
                FileHandle.standardOutput.write(Data((message + "\n").utf8))
            }
            note("geometry enabled=\(canResize) priority=\(canPace)")
            try? await Task.sleep(for: .seconds(2))
            guard self.generation == token, self.current == .desktop else { return }
            if let view = self.viewport(.fit) { self.session?.useRetinaDesktop(view) }
            try? await Task.sleep(for: .seconds(3))
            guard self.generation == token, self.current == .desktop else { return }
            self.remoteWindows.show(id)
            for step in 0..<24 {
                try? await Task.sleep(for: .milliseconds(500))
                guard self.generation == token, let window = self.remoteWindows.open[id],
                      let pic = window.contentView as? PictureView else { return }
                if step == 5, canResize, self.current == .window(id), window.isKeyWindow {
                    window.setContentSize(NSSize(width: 860, height: 550))
                }
                let w = window.frame.width, h = window.frame.height
                note("geometry \(step) key=\(window.isKeyWindow) local=\(Int(w))x\(Int(h)) received=\(Int(pic.frameSize.width))x\(Int(pic.frameSize.height))")
            }
            self.remoteWindows.open[id]?.close()
        }
    }

    func windowDidResize(_ notification: Notification) { resized() }
    func windowDidEndLiveResize(_ notification: Notification) { resized() }
    func windowDidChangeScreen(_ notification: Notification) { resized() }
    func windowDidBecomeKey(_ notification: Notification) {
        stage.refreshShortcut()
        remoteWindows.focus(.desktop)
    }
    func windowDidResignKey(_ notification: Notification) {
        viewer.track(nil)
        stage.releaseInput()
        stage.refreshShortcut()
    }
    func windowWillClose(_ notification: Notification) { disconnect() }
    func applicationWillTerminate(_ notification: Notification) { remoteWindows.rememberOpenWindows(); remoteWindows.clear() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

extension ViewerApp {
    @objc private func showControls() { viewer.show() }

    private func setControlsPinned(_ value: Bool) {
        viewer.pin(value)
        pin.state = value ? .on : .off
        pin.toolTip = value ? "Unpin controls" : "Keep controls visible"
        pinItem?.state = pin.state
    }

    @objc private func pinControls() {
        setControlsPinned(!viewer.pinned)
        window.makeFirstResponder(stage)
    }

    @objc private func hideControls() {
        setControlsPinned(false)
        window.makeFirstResponder(stage)
    }

    private func flash(_ message: String) {
        guard !locked else { return }
        messageTimer?.cancel()
        banner.stringValue = "  \(message)  "
        banner.isHidden = false
        let job = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.messageTimer = nil
            self.banner.isHidden = !self.locked
        }
        messageTimer = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: job)
    }

    private func scaleLabel(width: Int, height: Int) -> String {
        guard let settings else { return "" }
        if showingVirtual, let desktop = settings.virtualDesktopState, desktop.shown,
           let size = desktop.size, let geometry = VirtualDesktopState.parse(size) {
            if Double(width) == 2 * Double(geometry.widthPt), Double(height) == 2 * Double(geometry.heightPt) {
                return " · Retina 2×"
            }
            if width == geometry.widthPt, height == geometry.heightPt { return " · 1×" }
            return " · Scaled"
        }
        let away = settings.away
        let scale = (away?.awayRunning == true ? away?.awayCaptureScale : away?.homeCaptureScale)
            ?? settings.settings.captureScale
        return scale >= 1.5 && !settings.softwareEncoder ? " · Retina on" : " · Standard"
    }

    private func updateResolutionMenu() {
        var title = "Retina"
        defer {
            if let label = sizes.item(at: 0), label.title != title { label.title = title }
        }
        sizes.isEnabled = !locked && current == .desktop && settings?.sessionPaired == true
        guard let state = settings, sizes.isEnabled else { return }
        let desktop = state.virtualDesktopState
        let ready = (canNameDesktop || showingVirtual) && state.settings.virtualDesktop != nil &&
            desktop?.available == true && desktop?.matchesDevice != false
        let retina = state.settings.captureScale >= 1.5
        sizes.item(at: 1)?.state = retina && !showingVirtual ? .on : .off
        sizes.item(at: 1)?.isEnabled = !retina
        // Only the requested mode can be active. A matching raster on a
        // physical display is not confirmation of a virtual desktop.
        let matched = showingVirtual && retina && viewport(target).map {
            stage.frameSize == CGSize(width: 2 * $0.width, height: 2 * $0.height)
        } == true
        if matched {
            title = target.shortTitle
            pendingSize?.cancel()
            pendingSize = nil
        }
        for mode in MacViewerKit.Picture.Size.allCases {
            let item = sizes.item(at: mode.rawValue + 2)
            item?.isEnabled = ready
            item?.state = matched && target == mode ? .on : .off
        }
        if desktop?.matchesDevice == false {
            sizes.toolTip = "The Mac has a fixed virtual size. Choose This Device on the host."
        } else if !ready {
            sizes.toolTip = desktop?.note ?? "Virtual Desktop is unavailable on this host."
        } else {
            sizes.toolTip = "Current display keeps the Mac’s layout. Virtual Fit matches this window’s backing pixels."
        }
    }

    @objc private func chooseResolution() {
        guard let state = settings, sizes.isEnabled else { return }
        let index = sizes.indexOfSelectedItem
        guard index > 0, sizes.item(at: index)?.isEnabled == true else { return }
        let mode = MacViewerKit.Picture.Size(rawValue: index - 2)
        let token = generation
        let apply = { [weak self] in
            guard let self, self.generation == token, !self.locked, self.current == .desktop,
                  self.settings?.sessionPaired == true else { return }
            self.stage.releaseInput()
            if let mode, let request = self.viewport(mode) {
                self.resize?.cancel()
                self.target = mode
                self.session?.useRetinaDesktop(request)
                self.pendingSize?.cancel()
                let check = DispatchWorkItem { [weak self] in
                    guard let self, self.current == .desktop, self.target == mode else { return }
                    self.pendingSize = nil
                    if !self.showingVirtual {
                        self.flash(self.settings?.virtualDesktopState?.note ?? "Still on the original display. Check Host → Show Virtual Desktop.")
                    } else if mode != .fit {
                        self.flash("The host is sending a different size. Check the received pixels in the toolbar.")
                    }
                }
                self.pendingSize = check
                DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: check)
            } else if index == 1 {
                self.session?.change(.retina(true))
            }
            self.window.makeFirstResponder(self.stage)
            self.viewer.show()
        }
        if state.settings.captureScale >= 1.5 && state.settings.virtualDesktop == true {
            apply()
            return
        }
        let sheet = NSAlert()
        sheet.messageText = mode == nil ? "Use Retina on the current display?" : "Use a Retina Virtual Desktop?"
        sheet.informativeText = (mode == nil
            ? "Keep this desktop and request its native capture scale."
            : "Enable Retina capture and switch to a separate desktop. Your current windows may remain on the first display.") +
            " Other viewers may see the change. " +
            (state.persistent ? "This Mac saves the settings." : "Settings last until the host quits.")
        sheet.addButton(withTitle: "Apply")
        sheet.addButton(withTitle: "Cancel")
        sheet.beginSheetModal(for: window) { [weak self] result in
            if result == .alertFirstButtonReturn { apply() }
            else if let self { self.window.makeFirstResponder(self.stage) }
        }
    }
}

private extension MacViewerKit.Picture.Size {
    var shortTitle: String {
        switch self {
        case .fit: return "Virtual Fit"
        case .uhd: return "Virtual 4K"
        case .fiveK: return "Virtual 5K"
        }
    }

    var menuTitle: String {
        switch self {
        case .fit: return shortTitle + " · Match window"
        case .uhd: return shortTitle + " · 3840×2160"
        case .fiveK: return shortTitle + " · 5120×2880"
        }
    }
}
