import Foundation

/// The Virtual Desktop's size: its window's, or 4K or 5K whatever the window, which then shows it scaled. Each at Retina. The
/// other Mac takes it from the viewport as it takes a window's size. From the viewer of 7547.
enum DesktopSize: String, CaseIterable {
    case fit, uhd, fiveK

    static var current: DesktopSize {
        get { UserDefaults.standard.string(forKey: "SillClient.desktopSize").flatMap(DesktopSize.init) ?? .fit }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "SillClient.desktopSize") }
    }

    /// In points; nil: the window's.
    var points: CGSize? {
        switch self {
        case .fit: nil
        case .uhd: CGSize(width: 1920, height: 1080)
        case .fiveK: CGSize(width: 2560, height: 1440)
        }
    }

    var label: String {
        switch self {
        case .fit: "Size of Its Window"
        case .uhd: "4K, 3840 × 2160"
        case .fiveK: "5K, 5120 × 2880"
        }
    }
}
