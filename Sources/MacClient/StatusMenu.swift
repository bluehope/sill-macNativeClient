import AppKit
import ServiceManagement
import StreamProtocol

/// Sill's controls, in the menu bar's status item, so the menu bar itself is the controlled app's:
/// the connection (Connect…, Disconnect), the other Mac's windows (each opens as a window here, a
/// check on those open, a dot on the one streaming) with the Desktop and its apps to open, the
/// other Mac's streaming settings (as its own menu has them, kind 17), the gestures macOS keeps
/// for itself here, Capture System Shortcuts and Launch at Login. Built afresh each time it opens.
/// Main thread.
final class StatusMenu: NSObject, NSMenuDelegate {
    private unowned let app: AppDelegate
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var client: StreamClient { app.client }

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: ViewerApp.name)
        image?.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    /// Drops the menu down, as a click on the icon does.
    func open() { item.button?.performClick(nil) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if client.connected {
            menu.addItem(header("Connected to \(client.macName)" + (client.linkStats.map { " · \($0.fps) fps" } ?? "")))
            windowItems(into: menu)
            menu.addItem(.separator())
            menu.addItem(toggle("Keep Controls Visible", ControlBar.pinned) { ControlBar.pinned.toggle() })
            settingsItems(into: menu)
            menu.addItem(.separator())
            menu.addItem(submenu("Gestures", gestureItems()))
            if client.hostInputSource {
                menu.addItem(action("Switch Input Source") { [weak self] in self?.client.sendInput(.inputSource(language: nil)) })
                let choices = InputSourceShortcut.Choice.allCases.map { choice in
                    let item = action(choice.label) { [weak self] in
                        InputSourceShortcut.Choice.current = choice
                        self?.app.windows.inputSourceShortcutChanged()
                    }
                    item.state = InputSourceShortcut.Choice.current == choice ? .on : .off
                    return item
                }
                menu.addItem(submenu("Input Source Shortcut", choices, subtitle: InputSourceShortcut.Choice.current.label))
            }
            menu.addItem(captureItem())
            menu.addItem(shareClipboardItem())
            menu.addItem(clipboardChoices())
            if ClipboardPolicy.viewerNeedsAccessHelp(access: ClipboardPasteboard.access, switchOn: ClipboardSync.enabled && ClipboardSync.Part.sends.on) {
                let allow = action("Allow Clipboard Access…") {
                    if !NSWorkspace.shared.open(ClipboardPolicy.pastePrivacyURL),
                       let root = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
                        NSWorkspace.shared.open(root)
                    }
                }
                allow.toolTip = "Set this app to Allow under Paste from Other Apps in Privacy & Security. Copies from the other Mac still arrive."
                menu.addItem(allow)
            }
            menu.addItem(playSoundItem())
            if let note = client.fileNote { menu.addItem(self.note(note)) }
            if let key = NSApp.orderedWindows.first(where: { $0 is StreamWindow && $0.styleMask.contains(.fullScreen) }) {
                menu.addItem(action("Exit Full Screen") { key.toggleFullScreen(nil) })
            }
            menu.addItem(.separator())
            menu.addItem(action("Connect to Another Mac…") { [weak self] in self?.app.showConnectWindow() })
            menu.addItem(action("Disconnect") { [weak self] in self?.app.disconnect() })
        } else {
            menu.addItem(header(client.status))
            if client.reconnecting { menu.addItem(action("Stop Reconnecting") { [weak self] in self?.app.disconnect() }) }
            for mac in client.macs {
                menu.addItem(action(mac.name + (mac.word.map { " — \($0)" } ?? "")) { [weak self] in
                    self?.client.connect(to: mac)
                    self?.app.showConnectWindow()
                })
            }
            menu.addItem(action("Connect to a Mac…") { [weak self] in self?.app.showConnectWindow() })
            menu.addItem(captureItem())
        }
        menu.addItem(.separator())
        menu.addItem(loginItem())
        menu.addItem(action("Quit \(ViewerApp.name)") { NSApp.terminate(nil) })
    }

    // MARK: Windows

    func windowItems(into menu: NSMenu) {
        let open = app.windows.openSources
        menu.addItem(.separator())
        if client.hostDisplays.isEmpty {
            let desktop = action("Desktop") { [weak self] in self?.app.windows.open(.desktop) }
            desktop.image = NSImage(systemSymbolName: "menubar.dock.rectangle", accessibilityDescription: nil)
            mark(desktop, source: .desktop, open: open)
            menu.addItem(desktop)
            if client.hostVirtualDesktop {
                let item = toggle("Virtual Desktop, Fits This Window", client.showsVirtualDesktop) { [weak self] in
                    self?.app.windows.open(.desktop)
                    self?.client.showVirtualDesktop()
                }
                item.toolTip = "A display \(client.macName) makes for this Mac, at Retina and the size of the window here."
                menu.addItem(item)
            }
            if client.hostDesktopStops > 1 {
                menu.addItem(action("Show Next Display") { [weak self] in
                    self?.app.windows.open(.desktop)
                    self?.client.showNextDisplay()
                })
            }
        } else {
            // Each of the other Mac's displays, a Desktop window of its own.
            for d in client.hostDisplays {
                let source = StreamSource.window(DesktopWindow.id(display: d.id))
                let item = action(client.hostDisplays.count > 1 ? "Desktop — \(d.name)" : "Desktop") { [weak self] in
                    self?.app.windows.open(source)
                }
                item.image = NSImage(systemSymbolName: "menubar.dock.rectangle", accessibilityDescription: nil)
                mark(item, source: source, open: open)
                menu.addItem(item)
            }
        }
        displayItems(into: menu)
        // By app, as the Dock groups them: the app opens all its windows; each window opens alone.
        var appOrder: [String] = []
        var byApp: [String: [WindowInfo]] = [:]
        for w in client.windows {
            if byApp[w.bundleID] == nil { appOrder.append(w.bundleID) }
            byApp[w.bundleID, default: []].append(w)
        }
        for app in appOrder {
            let windows = byApp[app] ?? []
            let name = windows.first?.appName ?? app
            let header = action(windows.count > 1 ? "\(name) — all \(windows.count) windows" : name) { [weak self] in
                guard let self else { return }
                for (i, w) in windows.enumerated() { self.app.windows.open(.window(w.id), focus: i == windows.count - 1) }
            }
            header.image = icon(client.icons[app])
            if windows.count == 1 { mark(header, source: .window(windows[0].id), open: open) }
            menu.addItem(header)
            guard windows.count > 1 else { continue }
            for w in windows {
                let title = w.title.isEmpty ? w.appName : w.title
                let item = action(Self.clip(title)) { [weak self] in self?.app.windows.open(.window(w.id)) }
                item.indentationLevel = 1
                item.toolTip = title
                mark(item, source: .window(w.id), open: open)
                menu.addItem(item)
            }
        }
        if client.windows.isEmpty { menu.addItem(note("No windows on \(client.macName)")) }
        var apps: [NSMenuItem] = []
        for a in client.apps {
            let item = action(a.name) { [weak self] in self?.client.launch(bundleID: a.bundleID) }
            item.image = icon(client.icons[a.bundleID])
            apps.append(item)
        }
        menu.addItem(submenu("Open App", apps.isEmpty ? [note("Still listing apps…")] : apps))
        menu.addItem(submenu("Workspaces", workspaceItems()))
        if client.hostGivesFiles { menu.addItem(action("Get Files from \(client.macName)…") { [weak self] in self?.getFiles() }) }
    }

    /// Where to save them first, then the files, in a panel on the other Mac.
    private func getFiles() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.prompt = "Save Here"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let chosen: (NSApplication.ModalResponse) -> Void = { [client] answer in
            if answer == .OK, let folder = panel.url { client.getFiles(into: folder) }
        }
        let window = app.windows.front
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        guard let window else { return panel.begin(completionHandler: chosen) }
        if window.attachedSheet == nil { panel.beginSheetModal(for: window, completionHandler: chosen) }
    }

    /// What gives way on `display` while the link is behind.
    private func priorityItem(_ display: String) -> NSMenuItem {
        let now = StreamPriority.motion(display)
        let items = [(false, "Resolution"), (true, "Frame Rate")].map { motion, name in
            let item = action(name) { [weak self] in
                StreamPriority.set(motion, display)
                self?.app.windows.priorityChanged()
            }
            item.state = now == motion ? .on : .off
            return item
        }
        let item = submenu("Priority", items, subtitle: now ? "Frame Rate" : "Resolution")
        item.toolTip = "While the connection is behind: Resolution keeps text sharp, Frame Rate makes the picture smaller to keep it moving."
        return item
    }

    private func workspaceItems() -> [NSMenuItem] {
        let saved = Workspace.all(of: client.macName).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        let opens = saved.map { name, workspace in action(name) { [weak self] in self?.app.windows.openWorkspace(workspace) } }
        let save = action("Save This Workspace…") { [weak self] in self?.app.windows.saveWorkspace() }
        save.isEnabled = app.windows.front != nil
        guard !saved.isEmpty else { return [save] }
        let forgets = saved.map { name, _ in action(name) { [client] in Workspace.save(nil, named: name, of: client.macName) } }
        return opens + [.separator(), save, submenu("Forget", forgets)]
    }

    /// The Virtual Desktop's size, and the displays added to the other Mac.
    func displayItems(into menu: NSMenu) {
        if client.hostVirtualDesktop {
            let sizes = DesktopSize.allCases.map { size in
                let item = action(size.label) { [weak self] in self?.app.windows.chooseDesktopSize(size) }
                item.state = DesktopSize.current == size ? .on : .off
                return item
            }
            menu.addItem(submenu("Virtual Desktop Size", sizes, subtitle: DesktopSize.current.label))
        }
        guard client.hostAddsDisplays else { return }
        addedDisplayItems(into: menu)
        menu.addItem(action("Manage Displays…") { [weak self] in self?.app.windows.displayPanel.show() })
    }

    func addedDisplayItems(into menu: NSMenu) {
        func sizes(_ slot: UInt32?) -> [NSMenuItem] {
            let choices = [("5K, 5120 × 2880", CGSize(width: 5120, height: 2880)), ("4K, 3840 × 2160", CGSize(width: 3840, height: 2160)),
                           ("2560 × 1440", CGSize(width: 2560, height: 1440))]
            let fits = slot.map(app.windows.fittedDisplays.contains) ?? false
            return choices.map { name, size in
                let item = action(name) { [weak self] in
                    if let slot { self?.app.windows.setFits(false, slot: slot) }
                    self?.client.addDisplay(size, slot: slot)
                }
                item.state = !fits && client.addedDisplays.contains { $0.slot == slot && CGSize(width: $0.width, height: $0.height) == size } ? .on : .off
                return item
            }
        }
        for display in client.addedDisplays {
            let slot = display.slot, fits = app.windows.fittedDisplays.contains(slot)
            let fit = toggle("Size of Its Window", fits) { [weak self] in self?.app.windows.setFits(!fits, slot: slot) }
            let remove = action("Remove") { [weak self] in
                self?.app.windows.setFits(false, slot: slot)
                self?.client.removeDisplay(slot)
            }
            let priority = client.hostStreamPriority ? [priorityItem("added \(slot)")] : []
            menu.addItem(submenu("Added Display \(slot)", [fit] + sizes(slot) + [.separator()] + priority + [remove],
                                 subtitle: "\(display.width) × \(display.height)"))
        }
        if client.addedDisplays.count < AddedDisplay.limit { menu.addItem(submenu("Add a Display", sizes(nil))) }
    }

    /// A check on a window open here, and "streaming" after the one the other Mac streams now.
    private func mark(_ item: NSMenuItem, source: StreamSource, open: Set<StreamSource>) {
        item.state = open.contains(source) ? .on : .off
        guard app.windows.local(client.active) == source else { return }
        let text = NSMutableAttributedString(string: item.title + "  ")
        text.append(NSAttributedString(string: "streaming", attributes: [.foregroundColor: NSColor.secondaryLabelColor,
                                                                         .font: NSFont.menuFont(ofSize: 11)]))
        item.attributedTitle = text
    }

    // MARK: Settings (kind 17, as the other Mac's own menu has them)

    func settingsItems(into menu: NSMenu) {
        if client.hostRebuildDesk {
            let item = action("Refresh Picture") { [weak self] in self?.client.refreshPicture() }
            item.toolTip = "\(client.macName) starts its captures again, for a picture that came out black or wrong."
            menu.addItem(item)
        }
        if let display = app.windows.displayShown, client.hostStreamPriority { menu.addItem(priorityItem(display)) }
        guard let s = client.hostSettings else {
            menu.addItem(note(client.hostVersion == nil && client.connectedAt.map({ Date().timeIntervalSince($0) > 2 }) == true
                              ? "Update Sill on \(client.macName) to change its settings here" : "Reading \(client.macName)’s settings…"))
            return
        }
        var quality = QualityPreset.allCases.map { p -> NSMenuItem in
            let item = action("\(p.name) — \(p.rawValue / 1_000_000) Mbps") { [weak self] in self?.client.changeSettings(HostSettingsChange(bitrate: p.rawValue)) }
            item.state = s.bitrate == p.rawValue ? .on : .off
            return item
        }
        if QualityPreset(rawValue: s.bitrate) == nil {
            let custom = note("Custom — \(s.bitrate / 1_000_000) Mbps")
            custom.state = .on
            quality.append(custom)
        }
        menu.addItem(submenu("Quality", quality, subtitle: QualityPreset(rawValue: s.bitrate)?.name))
        let resolution = [(2.0, "Retina"), (1.0, "Standard")].map { scale, name -> NSMenuItem in
            let item = action(name) { [weak self] in self?.client.changeSettings(HostSettingsChange(captureScale: scale)) }
            item.state = s.captureScale == scale ? .on : .off
            return item
        }
        menu.addItem(submenu("Resolution", resolution, subtitle: s.captureScale == 2 ? "Retina" : "Standard"))
        if client.hostVideoColors {
            let colors = VideoColor.allCases.map { color -> NSMenuItem in
                let item = action(color.label) { [weak self] in self?.client.ask(for: color) }
                item.state = StreamClient.wantedColor == color ? .on : .off
                return item
            }
            menu.addItem(submenu("Color", colors, subtitle: client.videoColor?.label))   // what comes, which may not be what is asked
        }
        let rates = SettingsChoices.maxFPS.map { fps -> NSMenuItem in
            let item = action("Up to \(fps) fps") { [weak self] in self?.client.changeSettings(HostSettingsChange(maxFPS: fps)) }
            item.state = s.maxFPS == fps ? .on : .off
            return item
        }
        menu.addItem(submenu("Frame Rate", rates, subtitle: "\(s.maxFPS) fps"))
        if let audio = s.sendAudio {
            menu.addItem(toggle("Send Audio", audio) { [weak self] in self?.client.changeSettings(HostSettingsChange(sendAudio: !audio)) })
        }
        menu.addItem(toggle("Prioritize Encoding Speed", s.prioritizeSpeed) { [weak self] in
            self?.client.changeSettings(HostSettingsChange(prioritizeSpeed: !s.prioritizeSpeed))
        })
        if let virtual = s.virtualDesktop {
            menu.addItem(toggle("Virtual Desktop", virtual) { [weak self] in
                self?.client.changeSettings(HostSettingsChange(virtualDesktop: !virtual))
            })
            menu.addItem(toggle("Start on the Virtual Desktop", StreamClient.startsOnVirtualDesktop) { StreamClient.startsOnVirtualDesktop.toggle() })
        }
        // No Virtual Display item: the iPad's staging of the one streamed window. This viewer's windows
        // always live on Sill's desk, a display of their own each, whatever that setting says.
        if let direct = s.directWireless {
            menu.addItem(toggle("Direct Wireless Connection", direct) { [weak self] in
                self?.client.changeSettings(HostSettingsChange(directWireless: !direct))
            })
        }
    }

    // MARK: Gestures and keys

    private func gestureItems() -> [NSMenuItem] {
        let gestures: [(String, TrackpadGestures.Gesture, Int)] = [
            ("Mission Control", .swipeUp, 3), ("App Exposé", .swipeDown, 3), ("Previous Space", .swipeRight, 3),
            ("Next Space", .swipeLeft, 3), ("Show Desktop", .spread, 4), ("Show Apps", .pinch, 4),
        ]
        return gestures.map { title, gesture, fingers in
            action(title) { [weak self] in _ = self?.client.sendGesture(gesture, fingers: fingers) }
        }
    }

    private func captureItem() -> NSMenuItem {
        let item = toggle("Capture System Shortcuts", SystemKeyTap.shared.enabled) {
            SystemKeyTap.shared.enabled.toggle()
        }
        item.toolTip = "⌘Tab, ⌘Space and the other shortcuts go to the other Mac while its window has the keyboard. ⌃⌥⌘⎋ gives the keyboard back."
        return item
    }

    func toggleSound() {
        AudioPlayer.enabled.toggle()
        client.takesSound(AudioPlayer.enabled)
        if !AudioPlayer.enabled { app.audio.stop() }
    }

    private func playSoundItem() -> NSMenuItem {
        let item = toggle("Play Sound", AudioPlayer.enabled) { [weak self] in self?.toggleSound() }
        item.toolTip = "The sound of what \(client.macName) streams, while Send Audio is on there."
        return item
    }

    /// Launch at login, as Sill.app has it (SMAppService.mainApp): the system's status is the truth, read
    /// as the menu opens, and the user can switch it off in System Settings › General › Login Items.
    /// It records this copy's path, so it follows the copy in ~/Applications or /Applications.
    private func loginItem() -> NSMenuItem {
        let service = SMAppService.mainApp
        let on = service.status == .enabled || service.status == .requiresApproval
        let item = toggle("Launch at Login", on) {
            do {
                if on { try service.unregister() } else { try service.register() }
            } catch {
                print("Launch at login could not be turned \(on ? "off" : "on"): \(error.localizedDescription)")
            }
        }
        if service.status == .requiresApproval {
            item.toolTip = "Waiting for your approval in System Settings › General › Login Items."
        }
        item.isEnabled = Bundle.main.bundleURL.pathExtension == "app"
        return item
    }

    private func shareClipboardItem() -> NSMenuItem {
        let item = toggle("Share Clipboard", ClipboardSync.enabled) { ClipboardSync.enabled.toggle() }
        item.toolTip = ClipboardPolicy.hostTakes(client.hostClipboard) ? "Copies on either Mac paste on the other." : "\(client.macName)’s Sill does not share its clipboard yet."
        item.isEnabled = ClipboardPolicy.hostTakes(client.hostClipboard)
        return item
    }

    /// What Share Clipboard shares, and its text once by hand.
    private func clipboardChoices() -> NSMenuItem {
        let names: [(ClipboardSync.Part, String)] = [(.sends, "Send Copies Made Here"), (.receives, "Receive Copies from \(client.macName)"), (.images, "Include Images")]
        let parts = names.map { part, name in
            let item = toggle(name, part.on) { part.on.toggle() }
            item.isEnabled = ClipboardSync.enabled
            return item
        }
        let now = action("Send Text Now") { [weak self] in self?.app.clipboardSync?.sendNow() }
        let item = submenu("Clipboard", parts + [.separator(), now])
        item.isEnabled = ClipboardPolicy.hostTakes(client.hostClipboard)
        return item
    }

    // MARK: Items

    private func header(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
    private func note(_ text: String) -> NSMenuItem { header(text) }

    private func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureItem(title: title, run: run)
        return item
    }

    private func toggle(_ title: String, _ on: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = action(title, run)
        item.state = on ? .on : .off
        return item
    }

    private func submenu(_ title: String, _ items: [NSMenuItem], subtitle: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let subtitle {
            let text = NSMutableAttributedString(string: title + "    ")
            text.append(NSAttributedString(string: subtitle, attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            item.attributedTitle = text
        }
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        items.forEach { menu.addItem($0) }
        item.submenu = menu
        return item
    }

    private func icon(_ image: NSImage?) -> NSImage? {
        guard let image = image?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    static func clip(_ s: String) -> String { s.count > 60 ? String(s.prefix(57)) + "…" : s }
}

/// A menu item that runs a closure.
final class ClosureItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
