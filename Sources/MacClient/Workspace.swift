import AppKit
import CryptoKit
import StreamProtocol

/// Keep remote titles out of defaults. A reused window number alone is never a match.
struct WorkspaceEntry: Codable {
    private let app: String
    private let label: String
    private let id: UInt32
    private let relative: CGRect
    let minimized: Bool
    let screen: Int

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init?(window: WindowInfo, frame: CGRect, in bounds: CGRect, screen: Int, minimized: Bool) {
        guard !window.bundleID.isEmpty, !bounds.isEmpty, !frame.isEmpty else { return nil }
        app = Self.digest(window.bundleID)
        label = Self.digest(window.title)
        id = window.id
        self.minimized = minimized
        self.screen = screen
        relative = CGRect(x: (frame.minX - bounds.minX) / bounds.width, y: (frame.minY - bounds.minY) / bounds.height,
                          width: frame.width / bounds.width, height: frame.height / bounds.height)
    }

    // A live retry must not substitute another window with the same name.
    func stillOpen(_ item: WindowInfo) -> Bool {
        item.id == id && Self.digest(item.bundleID) == app && Self.digest(item.title) == label
    }

    func match(_ items: [WindowInfo]) -> UInt32? {
        let candidates = items.filter { Self.digest($0.bundleID) == app && Self.digest($0.title) == label }
        return candidates.first(where: { $0.id == id })?.id ?? (candidates.count == 1 ? candidates.first?.id : nil)
    }

    func frame(in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, max(240, relative.width * bounds.width))
        let height = min(bounds.height, max(160, relative.height * bounds.height))
        return CGRect(x: bounds.minX + max(0, min(bounds.width - width, relative.minX * bounds.width)),
                      y: bounds.minY + max(0, min(bounds.height - height, relative.minY * bounds.height)),
                      width: width, height: height)
    }
}

/// The windows open here by a name, to open again in their places: of the other Mac's windows, and of its displays, those this
/// Mac added among them. Saved with each Mac. From the viewer of 7547.
struct Workspace: Codable {
    var entries: [WorkspaceEntry]
    /// The displays added to the other Mac, where each one's window was, and those at their window's size.
    var displays: [AddedDisplay]
    var fitted: Set<UInt32>
    var placements: [UInt32: DisplayPlacement]
    /// The Virtual Desktop's window, if one was open.
    var desktop: DisplayPlacement?

    private static func key(_ mac: String) -> String { "SillClient.workspaces." + mac }

    static func all(of mac: String) -> [String: Workspace] {
        UserDefaults.standard.data(forKey: key(mac)).flatMap { try? JSONDecoder().decode([String: Workspace].self, from: $0) } ?? [:]
    }

    static func save(_ workspace: Workspace?, named name: String, of mac: String) {
        var all = all(of: mac)
        all[name] = workspace
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key(mac))
    }
}

struct DisplayPlacement: Codable {
    let screen: Int
    private let relative: CGRect

    init?(frame: CGRect, in bounds: CGRect, screen: Int) {
        guard !bounds.isEmpty, !frame.isEmpty else { return nil }
        self.screen = screen
        relative = CGRect(x: (frame.minX - bounds.minX) / bounds.width, y: (frame.minY - bounds.minY) / bounds.height,
                          width: frame.width / bounds.width, height: frame.height / bounds.height)
    }

    func frame(in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, max(240, relative.width * bounds.width))
        let height = min(bounds.height, max(160, relative.height * bounds.height))
        return CGRect(x: bounds.minX + max(0, min(bounds.width - width, relative.minX * bounds.width)),
                      y: bounds.minY + max(0, min(bounds.height - height, relative.minY * bounds.height)),
                      width: width, height: height)
    }
}
