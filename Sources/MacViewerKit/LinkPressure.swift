import Foundation

/// A pong follows video already queued on the same connection. Track the
/// increase over the best round trip, not the difference between Mac clocks.
struct LinkPressure {
    private var floorRTT = Double.infinity
    private var late = 0
    private var clearSince: Double?
    private(set) var level = 0

    mutating func observe(rtt: Double, at now: Double) {
        guard rtt.isFinite, (0...18).contains(rtt) else { return }
        floorRTT = min(floorRTT, rtt)
        let extra = rtt - floorRTT
        late = extra >= 0.085 ? late + 1 : 0
        if extra >= 0.180 || late >= 4 {
            level = 2
        } else if late >= 2 {
            level = max(level, 1)
        }
        if extra > 0.050 || level == 0 { clearSince = nil; return }
        if let start = clearSince {
            if now - start >= 2 { level -= 1; clearSince = nil }
        } else { clearSince = now }
    }
}
