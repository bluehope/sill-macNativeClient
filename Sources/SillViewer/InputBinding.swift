import AppKit
import Carbon

/// macOS "Select the previous input source" (symbolic action 60).
/// Read once on keyboard acquisition. Missing, disabled and unsupported
/// bindings leave keyboard routing alone. The explicit menu still works.
struct InputBinding: Equatable {
    let key: UInt16
    let flags: NSEvent.ModifierFlags
    private static let supported: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    static let preference = "StudioInputShortcut"
    static var selection: Int {
        let stored = UserDefaults.standard.integer(forKey: preference)
        return (0...3).contains(stored) ? stored : 0
    }

    private init(spaceWith flags: NSEvent.ModifierFlags) {
        self.flags = flags
        key = UInt16(kVK_Space)
    }

    static func current() -> Self? {
        switch selection {
        case 1: return Self(spaceWith: [.control])
        case 2: return Self(spaceWith: [.control, .option])
        case 3: return nil
        default: break
        }
        let table = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                               "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        return InputBinding(entry: table?["60"])
    }

    init?(entry: Any?) {
        guard let row = entry as? [String: Any], row["enabled"] as? Bool == true,
              let value = row["value"] as? [String: Any], value["type"] as? String == "standard",
              let parameters = value["parameters"] as? [Int], parameters.count == 3,
              (0...127).contains(parameters[1]), parameters[2] > 0 else { return nil }
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(parameters[2]))
        guard modifiers.isSubset(of: Self.supported),
              !modifiers.intersection([.command, .option, .control]).isEmpty else { return nil }
        key = UInt16(parameters[1])
        flags = modifiers
    }

    func matches(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        code == key && modifiers.intersection(Self.supported.union(.function)) == flags
    }

    var carbonFlags: UInt32 {
        var bits = 0
        if flags.contains(.command) { bits |= cmdKey }
        if flags.contains(.control) { bits |= controlKey }
        if flags.contains(.option) { bits |= optionKey }
        if flags.contains(.shift) { bits |= shiftKey }
        return UInt32(bits)
    }
}
