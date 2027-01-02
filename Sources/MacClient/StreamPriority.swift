import Foundation
import StreamProtocol

/// What gives way while the link is behind, for each of the other Mac's displays: the resolution stays, for text, unless a
/// display was set to put frames first, for video. From the viewer of 7547.
enum StreamPriority {
    private static let key = "SillClient.motionFirst"

    /// "desktop" for the Mac's own displays and its Virtual Desktop, or an added display's slot.
    static func name(_ display: DisplayInfo?) -> String { display?.added.map { "added \($0)" } ?? "desktop" }

    static func motion(_ name: String) -> Bool { (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(name) }

    static func set(_ motion: Bool, _ name: String) {
        let others = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != name }
        UserDefaults.standard.set(motion ? others + [name] : others, forKey: key)
    }
}
