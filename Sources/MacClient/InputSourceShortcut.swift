import AppKit
import Carbon

/// This Mac's "Select the previous input source" while a stream has the keyboard. macOS takes that shortcut before any app
/// sees it, so it would change this Mac's input source and never reach the other one. Here it says what it means instead
/// (`InputEvent.inputSource`), and the other Mac changes its own source by its own shortcut: the two may differ.
///
/// The shortcut is read from System Settings each time a stream takes the keyboard. One that is off stays with macOS.
/// It is registered only while the stream has the keyboard. Main thread.
final class InputSourceShortcut {
    /// Which shortcut it is: this Mac's own, one of two fixed ones, or none (the menu still switches).
    enum Choice: Int, CaseIterable {
        case thisMacs, controlSpace, controlOptionSpace, off

        static var current: Choice {
            get { Choice(rawValue: UserDefaults.standard.integer(forKey: "SillClient.inputSourceShortcut")) ?? .thisMacs }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "SillClient.inputSourceShortcut") }
        }

        var label: String {
            switch self {
            case .thisMacs: "This Mac’s"
            case .controlSpace: "⌃Space"
            case .controlOptionSpace: "⌃⌥Space"
            case .off: "Off"
            }
        }

        var keys: Keys? {
            switch self {
            case .thisMacs: .thisMacs
            case .controlSpace: Keys(space: [.control])
            case .controlOptionSpace: Keys(space: [.control, .option])
            case .off: nil
            }
        }
    }

    struct Keys: Equatable {
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
        private static let known: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

        /// An entry of com.apple.symbolichotkeys: nil when it is off, or has no ⌘, ⌃ or ⌥.
        init?(_ entry: Any?) {
            guard let entry = entry as? [String: Any], entry["enabled"] as? Bool == true,
                  let value = entry["value"] as? [String: Any], let parameters = value["parameters"] as? [Int], parameters.count == 3,
                  (0...127).contains(parameters[1]), parameters[2] > 0 else { return nil }
            keyCode = UInt16(parameters[1])
            modifiers = NSEvent.ModifierFlags(rawValue: UInt(parameters[2])).intersection(Self.known)
            if modifiers.isDisjoint(with: [.command, .control, .option]) { return nil }
        }

        init(space modifiers: NSEvent.ModifierFlags) { (keyCode, self.modifiers) = (UInt16(kVK_Space), modifiers) }

        /// This Mac's now (symbolic hotkey 60).
        static var thisMacs: Keys? {
            CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
            let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
            return Keys(all?["60"])
        }

        func match(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
            keyCode == self.keyCode && flags.intersection(Self.known) == modifiers
        }

        fileprivate var carbonModifiers: UInt32 {
            let bits: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.control, controlKey), (.option, optionKey), (.shift, shiftKey)]
            return UInt32(bits.filter { modifiers.contains($0.0) }.reduce(0) { $0 | $1.1 })
        }
    }

    private(set) var keys: Keys?
    private let pressed: (Keys) -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(pressed: @escaping (Keys) -> Void) { self.pressed = pressed }
    deinit { stop() }

    func start() {
        let now = Choice.current.keys
        if now == keys, hotKey != nil { return }
        stop()
        guard let now else { return }
        keys = now
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let me = Unmanaged<InputSourceShortcut>.fromOpaque(context).takeUnretainedValue()
            if let keys = me.keys { me.pressed(keys) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        RegisterEventHotKey(UInt32(now.keyCode), now.carbonModifiers, EventHotKeyID(signature: 0x53494C4C, id: 1),   // "SILL"
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        (hotKey, handler, keys) = (nil, nil, nil)
    }
}
