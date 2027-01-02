import Foundation

/// What keeps this Host apart from Sill.app and from any other on this Mac: its own port, name in the lists, and identity.
/// Its bundle ID keeps its settings and privacy grants apart (Scripts/make-trial-host.sh).
enum Trial {
    static let port = 7548
    static let name = "Sill Host Preview"
    /// Its key and paired devices: a folder only this user can read, as SSH keeps its keys. In the login keychain, macOS asks for
    /// the password again after every build that no Developer ID signs.
    static var identityFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(name)/identity", isDirectory: true)
    }
    static var macName: String { (Host.current().localizedName ?? "Mac") + " · Preview" }
}
