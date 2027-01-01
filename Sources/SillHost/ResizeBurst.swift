import Foundation
import CoreGraphics

/// One selection lifetime. A rapid drag may skip intermediate sizes, but the
/// last changed size must survive even when no more catalog callbacks arrive.
struct ResizeBurst {
    private var candidate: CGSize?
    private var began = 0.0
    private var changedAt = 0.0
    mutating func ready(_ size: CGSize, from running: CGSize, now: TimeInterval) -> Bool {
        guard size.width > 0, size.height > 0, size != running else {
            self = ResizeBurst()
            return false
        }
        if candidate == nil { began = now }
        if candidate != size {
            candidate = size
            changedAt = now
        }
        guard now - changedAt >= 0.16 || now - began >= 1.40 else { return false }
        self = ResizeBurst()
        return true
    }
}
