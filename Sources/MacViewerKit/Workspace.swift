import Foundation
import CryptoKit
import StreamProtocol

/// Keep remote titles out of defaults. A reused window number alone is never a match.
package struct WorkspaceEntry: Codable {
    private let app: String
    private let label: String
    private let id: UInt32
    private let relative: CGRect
    package let minimized: Bool
    package let screen: Int

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    package init?(window: WindowInfo, frame: CGRect, in bounds: CGRect, screen: Int, minimized: Bool) {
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
    package func stillOpen(_ item: WindowInfo) -> Bool {
        item.id == id && Self.digest(item.bundleID) == app && Self.digest(item.title) == label
    }

    package func match(_ items: [WindowInfo]) -> UInt32? {
        let candidates = items.filter { Self.digest($0.bundleID) == app && Self.digest($0.title) == label }
        return candidates.first(where: { $0.id == id })?.id ?? (candidates.count == 1 ? candidates.first?.id : nil)
    }

    package func frame(in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, max(240, relative.width * bounds.width))
        let height = min(bounds.height, max(160, relative.height * bounds.height))
        return CGRect(x: bounds.minX + max(0, min(bounds.width - width, relative.minX * bounds.width)),
                      y: bounds.minY + max(0, min(bounds.height - height, relative.minY * bounds.height)),
                      width: width, height: height)
    }
}

package struct Workspace: Codable {
    package var entries: [WorkspaceEntry]
    package var preferences: [String: Bool]
    package var displays: [MacSurface]?
    package var fittedDisplays: Set<UInt32>?
    package var placements: [UInt32: DisplayPlacement]?
    package init(entries: [WorkspaceEntry], preferences: [String: Bool], displays: [MacSurface] = []) {
        self.displays = displays
        self.entries = entries
        self.preferences = preferences
    }
}


package struct DisplayPlacement: Codable {
    package let screen: Int
    private let relative: CGRect

    package init?(frame: CGRect, in bounds: CGRect, screen: Int) {
        guard !bounds.isEmpty, !frame.isEmpty else { return nil }
        self.screen = screen
        relative = CGRect(x: (frame.minX - bounds.minX) / bounds.width, y: (frame.minY - bounds.minY) / bounds.height,
                          width: frame.width / bounds.width, height: frame.height / bounds.height)
    }

    package func frame(in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, max(240, relative.width * bounds.width))
        let height = min(bounds.height, max(160, relative.height * bounds.height))
        return CGRect(x: bounds.minX + max(0, min(bounds.width - width, relative.minX * bounds.width)),
                      y: bounds.minY + max(0, min(bounds.height - height, relative.minY * bounds.height)),
                      width: width, height: height)
    }
}

extension MacSurface {
    /// The backing is already in pixels. Preserve aspect until one of the two axes saturates.
    package func fitted(to pixels: CGSize) -> Self? {
        guard slot != nil, window == nil, pixels.width.isFinite, pixels.height.isFinite,
              pixels.width >= 1, pixels.height >= 1 else { return nil }
        // Match VirtualDesktopSize.customRetinaLong/Short. A smaller mode
        // may be online only at 1x. A side display also needs 1280px of width.
        let landscape = pixels.width >= pixels.height
        let minWidth = landscape ? 1600 : 1280
        let minHeight = landscape ? 1080 : 1600
        let limit = min(5120 / pixels.width, 2880 / pixels.height)
        let scale = min(limit, max(1, CGFloat(minWidth) / pixels.width, CGFloat(minHeight) / pixels.height))
        var fit = self
        fit.width = max(minWidth, Int((min(5120, pixels.width * scale) / 4).rounded()) * 4)
        fit.height = max(minHeight, Int((min(2880, pixels.height * scale) / 4).rounded()) * 4)
        return fit
    }
}
