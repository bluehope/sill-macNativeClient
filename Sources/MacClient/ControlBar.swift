import AppKit
import Combine
import StreamProtocol

/// The controls over a Desktop window's picture, at its top centre: they take no room from the picture, so showing them
/// never changes the other Mac's resolution. They stay until their pin is let go; then they show while the pointer is at the
/// top centre. The menus are the status item's own (StatusMenu). None of them takes the keyboard from the stream. Main thread.
final class ControlBar: NSVisualEffectView {
    static let defaultsKey = "SillClient.keepsControls"
    static var pinned: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    private let client: StreamClient
    private let menus: () -> StatusMenu?
    private let row = NSStackView()
    private let match = NSButton(), clipboard = NSButton(), sound = NSButton(), input = NSButton(), pin = NSButton()
    private let stats = NSTextField(labelWithString: "")
    private var hide: DispatchWorkItem?
    private var timer: Timer?
    /// How files fare, in the numbers' place for a moment.
    private var note: (words: String, until: Date)?
    private var notes: AnyCancellable?
    /// The Virtual Desktop, at the size of its window.
    var onMatch: (() -> Void)?
    var onDisconnect: (() -> Void)?

    init(client: StreamClient, menus: @escaping () -> StatusMenu?) {
        (self.client, self.menus) = (client, menus)
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        row.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        row.spacing = 6
        stats.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        stats.textColor = .secondaryLabelColor
        stats.toolTip = "The picture as it arrives: its pixels, its color, its pictures a second, and the time a message takes there and back."
        for view in [popUp("Windows", "macwindow.on.rectangle") { $0.windowItems(into: $1) },
                     popUp("Displays", "display.2") { $0.displayItems(into: $1) },
                     button(match, "rectangle.arrowtriangle.2.outward", "Match Size: a Retina desktop the size of this window") { [weak self] in self?.onMatch?() },
                     popUp("Picture", "slider.horizontal.3") { $0.settingsItems(into: $1) },
                     button(input, "globe", "Switch Input Source") { [client] in client.sendInput(.inputSource(language: nil)) },
                     button(clipboard, "doc.on.clipboard", "") { [weak self] in self?.pressClipboard() },
                     button(sound, "speaker.wave.2", "Play Sound") { [weak self] in self?.menus()?.toggleSound(); self?.update() },
                     stats,
                     button(pin, "pin", "Keep Controls Visible") { [weak self] in self?.togglePin() },
                     button(NSButton(), "xmark.circle", "Disconnect") { [weak self] in self?.onDisconnect?() }] { row.addArrangedSubview(view) }
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
        notes = client.$fileNote.dropFirst().compactMap { $0 }.sink { [weak self] words in
            guard let self else { return }
            self.note = (words, Date().addingTimeInterval(6))
            self.isHidden = false
            self.update()
            if !Self.pinned { self.hideSoon(6) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Over `container`'s picture, on top of everything there.
    func show(in container: NSView) {
        if superview !== container {
            translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(self, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
                                         centerXAnchor.constraint(equalTo: container.centerXAnchor),
                                         widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -16)])
        } else if container.subviews.last !== self {
            container.addSubview(self, positioned: .above, relativeTo: nil)
        }
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.update() } }
        update()
        isHidden = false
        if !Self.pinned { hideSoon(3) }
    }

    func remove() {
        timer?.invalidate()
        timer = nil
        removeFromSuperview()
    }

    /// Whether a mouse event is on the controls: it is theirs, and goes to neither the picture nor the other Mac.
    func covers(_ event: NSEvent) -> Bool {
        !isHidden && superview.map { frame.contains($0.convert(event.locationInWindow, from: nil)) } == true
    }

    /// The pointer over the window, in the container's coordinates (nil: it left).
    func pointer(at point: NSPoint?) {
        guard let container = superview, !Self.pinned else { return }
        let top = container.isFlipped ? container.bounds.minY : container.bounds.maxY
        let zone = isHidden ? NSRect(x: container.bounds.midX - 110, y: top - 10, width: 220, height: 20) : frame.insetBy(dx: -10, dy: -12)
        if let point, zone.contains(point) {
            hide?.cancel()
            hide = nil
            isHidden = false
        } else if !isHidden, hide == nil {
            hideSoon(0.6)
        }
    }

    private func hideSoon(_ seconds: Double) {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hide = nil
            if !Self.pinned { self?.isHidden = true }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func togglePin() {
        Self.pinned.toggle()
        update()
        if !Self.pinned { hideSoon(1) }
    }

    private func pressClipboard() {
        if ClipboardSync.blocked { NSWorkspace.shared.open(ClipboardPolicy.pastePrivacyURL) } else { ClipboardSync.enabled.toggle() }
        update()
    }

    private func update() {
        func set(_ button: NSButton, _ symbol: String, on: Bool, enabled: Bool = true) {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.toolTip)
            button.contentTintColor = on ? .controlAccentColor : .secondaryLabelColor
            button.isEnabled = enabled
        }
        set(match, "rectangle.arrowtriangle.2.outward", on: client.showsVirtualDesktop && DesktopSize.current == .fit, enabled: client.hostVirtualDesktop)
        set(input, "globe", on: false, enabled: client.hostInputSource)
        let shares = ClipboardPolicy.hostTakes(client.hostClipboard)
        clipboard.toolTip = !shares ? "\(client.macName) does not share its clipboard."
            : ClipboardSync.blocked ? "Copies here don’t reach \(client.macName): click, and set \(ViewerApp.name) to Allow under Paste from Other Apps."
            : ClipboardSync.enabled ? "Share Clipboard: on" : "Share Clipboard: off"
        set(clipboard, ClipboardSync.blocked ? "exclamationmark.triangle" : "doc.on.clipboard", on: ClipboardSync.enabled && !ClipboardSync.blocked, enabled: shares)
        set(sound, AudioPlayer.enabled ? "speaker.wave.2" : "speaker.slash", on: AudioPlayer.enabled)
        set(pin, Self.pinned ? "pin.fill" : "pin", on: Self.pinned)
        if let note, note.until > Date() { return stats.stringValue = note.words }
        let size = client.videoSize
        stats.stringValue = size.width == 0 ? "Waiting for the picture…"
            : (["\(Int(size.width))×\(Int(size.height))", client.videoColor.map { String($0.label.prefix(5)) }, client.linkStats.map { "\($0.fps) fps" },
                client.linkStats?.rttMs.map { "\($0) ms" }] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Parts

    private func button(_ button: NSButton, _ symbol: String, _ title: String, _ run: @escaping () -> Void) -> NSButton {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.isBordered = false
        button.refusesFirstResponder = true
        button.target = self
        button.action = #selector(pressed(_:))
        runs[ObjectIdentifier(button)] = run
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }
    private var runs: [ObjectIdentifier: () -> Void] = [:]
    @objc private func pressed(_ sender: NSButton) { runs[ObjectIdentifier(sender)]?() }

    private func popUp(_ title: String, _ symbol: String, _ fill: @escaping (StatusMenu, NSMenu) -> Void) -> NSButton {
        let made = NSButton()
        _ = button(made, symbol, title) { [weak self, weak made] in
            guard let self, let made, let menus = self.menus() else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            fill(menus, menu)
            if menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
            guard !menu.items.isEmpty else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: made.isFlipped ? made.bounds.maxY + 6 : -6), in: made)
        }
        return made
    }
}
