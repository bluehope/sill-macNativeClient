import AppKit
import ApplicationServices

/// Capture System Shortcuts (the Mac menu's switch, off by default): ⌘Tab, ⌘Space, ⌃→, ⌘⇧3 and the
/// other keys macOS acts on before any app sees them go to the Mac being controlled instead, while
/// the stream has this app's keyboard. A session event tap, as Screen Sharing's own does; it needs
/// this app allowed in System Settings › Privacy & Security › Accessibility, and asks once.
///
/// The tap exists only while a stream view has the keyboard and the switch is on, and it lets every
/// event through untouched once either ends, so a key never sticks here. ⌃⌥⌘⎋ always reaches this
/// app (PictureView hands the keyboard back with it). Main thread; the tap's callback runs on
/// the main run loop.
@MainActor
final class SystemKeyTap {
    static let shared = SystemKeyTap()

    /// Accessibility is granted in System Settings, outside this app: look again each time the app
    /// comes back to the front, so the tap is there without the stream having to take the keyboard anew.
    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }
    static let defaultsKey = "SillClient.captureSystemShortcuts"

    private weak var view: PictureView?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.defaultsKey) }
        set {
            if !newValue { view?.releaseInput() }
            UserDefaults.standard.set(newValue, forKey: Self.defaultsKey)
            if newValue { _ = Self.trusted(prompt: true) }
            update()
        }
    }

    /// Whether this app may tap the keyboard. With `prompt`, macOS shows its alert the first time.
    static func trusted(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func attach(_ view: PictureView) {
        self.view = view
        update()
    }

    func detach(_ view: PictureView) {
        guard self.view === view else { return }
        self.view = nil
        update()
    }

    private func update() {
        let trusted = Self.trusted(prompt: false)
        if enabled, view != nil, trusted { install() } else { remove() }
    }

    private func install() {
        guard tap == nil else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<SystemKeyTap>.fromOpaque(info).takeUnretainedValue()
            return MainActor.assumeIsolated { me.handle(type, event) }
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            print("system shortcuts: no event tap (Accessibility not allowed)")
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        self.source = source
    }

    private func remove() {
        if let port = tap { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let view, view.window?.isKeyWindow == true, view.window?.firstResponder === view,
              let ns = NSEvent(cgEvent: event) else { return Unmanaged.passUnretained(event) }
        guard NSApp.isActive, !LocalHostInput.posted(ns) else { return Unmanaged.passUnretained(event) }
        let mods = ns.modifierFlags.intersection([.control, .option, .command, .shift])
        if ns.type == .keyDown, ns.keyCode == 53, mods == [.control, .option, .command] {
            view.releaseInput()
            enabled = false
            return nil
        }
        // Only system chords. Ordinary text, secure fields and other applications stay local to AppKit.
        if view.acceptsShortcuts, view.takeSystemChord(ns) { return nil }
        return Unmanaged.passUnretained(event)
    }
}
