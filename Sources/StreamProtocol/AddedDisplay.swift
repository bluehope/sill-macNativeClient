import Foundation

/// A display a Mac client adds to the host (kind 203, always the whole list): at Retina, `width` × `height` pixels. Only to a
/// host whose window list says `addedDisplays`.
public struct AddedDisplay: Codable, Hashable, Sendable {
    public var slot: UInt32
    public var width: Int
    public var height: Int
    public init(slot: UInt32, width: Int, height: Int) { self.slot = slot; self.width = width; self.height = height }

    public static let generation = 1
    public static let limit = 6

    /// What a host takes: each slot once, and sizes its encoder takes (5120 × 2880 at most, 1280 × 720 at least).
    public static func valid(_ list: [AddedDisplay]) -> Bool {
        list.count <= limit && Set(list.map(\.slot)).count == list.count && list.allSatisfy {
            (1...UInt32(limit)).contains($0.slot) && (1280...5120).contains($0.width) && (720...2880).contains($0.height)
                && $0.width % 4 == 0 && $0.height % 4 == 0
        }
    }
}
