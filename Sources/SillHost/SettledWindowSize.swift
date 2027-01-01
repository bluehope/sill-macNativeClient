import CoreGraphics
import Foundation

/// A single window, for one capture lifetime. Ignore the stream's own
/// dimensions and wait for two equal reads before rebuilding the encoder.
struct SettledWindowSize {
    private var candidate: CGSize?

    mutating func changed(_ size: CGSize?, from running: CGSize) -> Bool {
        guard let size, size.width > 0, size.height > 0, size != running else {
            candidate = nil
            return false
        }
        if candidate == size {
            candidate = nil
            return true
        }
        candidate = size
        return false
    }
}
