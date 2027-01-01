import Foundation

/// Which build of the viewer this is. A build for trying beside another has its own name and ID in its Info.plist
/// (Scripts/make-client-app.sh, SILL_CLIENT_ID and SILL_CLIENT_NAME), and with them its own settings, device key and Dock icons.
enum ViewerApp {
    static let standardID = "me.saffer.sill.client"
    static let id = Bundle.main.object(forInfoDictionaryKey: "SillViewerID") as? String ?? standardID
    static let name = id == standardID ? "Sill Viewer" : Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Sill Viewer"
}
