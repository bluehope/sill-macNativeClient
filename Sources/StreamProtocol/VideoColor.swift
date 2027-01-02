import Foundation

/// How finely the stream keeps color: HEVC's chroma sampling and its bits. 4:2:0 has one color for four pixels, which
/// softens colored text. A device asks for another in its viewport (`Viewport.color`), and only of a host whose window list
/// says `videoColors`. Every other host and device has 4:2:0, 8 bits.
public enum VideoColor: String, Codable, CaseIterable, Sendable {
    case c420 = "420-8", c422 = "422-10", c444 = "444-8", c444Ten = "444-10"

    public var label: String {
        switch self {
        case .c420: "4:2:0 · 8-bit"
        case .c422: "4:2:2 · 10-bit"
        case .c444: "4:4:4 · 8-bit"
        case .c444Ten: "4:4:4 · 10-bit"
        }
    }

    /// `WindowList.videoColors` from a host that takes `Viewport.color`.
    public static let generation = 1

    // HEVC SPS (7.3.2.2.1). Read the coded chroma and depth after profile_tier_level,
    // independently of the requested mode. No allocations based on untrusted dimensions.
    public static func inspect(_ sets: ParameterSets) -> VideoColor? {
        guard let sps = sets.sets.first(where: { ($0.first.map { ($0 >> 1) & 63 }) == 33 }) else { return nil }
        var rbsp: [UInt8] = [], zeros = 0, pos = 0
        for b in sps.dropFirst(2).prefix(1024) {
            if zeros >= 2 && b == 3 { zeros = 0; continue }
            zeros = b == 0 ? zeros + 1 : 0
            rbsp.append(b)
        }
        func read(_ n: Int) throws -> Int {
            guard pos + n <= rbsp.count * 8 else { throw Parse.end }
            var v = 0
            for _ in 0..<n {
                v = (v << 1) | Int((rbsp[pos/8] >> (7-pos%8)) & 1)
                pos += 1
            }
            return v
        }
        func ue() throws -> Int {
            var count = 0
            while try read(1) == 0 {
                count += 1
                if count > 24 { throw Parse.end }
            }
            return try (1 << count) - 1 + read(count)
        }
        do {
            _ = try read(4)
            let layers = try read(3)
            pos += 1 + 96
            if layers > 0 {
                let flags = try (0..<layers).map { _ in try read(2) }
                pos += 2 * (8 - layers)
                for f in flags { pos += (f & 2 != 0 ? 88 : 0) + (f & 1 != 0 ? 8 : 0) }
            }
            _ = try ue()
            let chroma = try ue()
            if chroma == 3 { _ = try read(1) }
            _ = try ue(); _ = try ue()
            if try read(1) != 0 { for _ in 0..<4 { _ = try ue() } }
            let depth = try ue() + 8
            guard try ue() + 8 == depth else { return nil }
            switch (chroma, depth) {
            case (1,8): return .c420
            case (2,10): return .c422
            case (3,8): return .c444
            case (3,10): return .c444Ten
            default: return nil
            }
        } catch { return nil }
    }
    private enum Parse: Error { case end }
}
