import Foundation

/// What keeps this Host apart from Sill.app and from any other on this Mac: its own port, name in the lists, and keychain items.
/// Its bundle ID keeps its settings and privacy grants apart (Scripts/make-trial-host.sh).
enum Trial {
    static let port = 7548
    static let name = "Sill Host Preview"
    static let keychainService = "io.github.bluehope.sill-host-preview"
    static var macName: String { (Host.current().localizedName ?? "Mac") + " · Preview" }
}
