/// The resolution-preserving half of the 7470 controller. Use only with a
/// negotiated single-desktop receipt stream. All times are host uptime.
/// No resizing, dropping HEVC references, or changes to the wire format.
struct TextAdmission {
    enum Mode: String {
        case off = "0", hold, cadence, both = "1"
        var holds: Bool { self == .both || self == .hold }
        var caps: Bool { self == .both || self == .cadence }
    }
    private let mode: Mode
    init(_ mode: Mode = .both) { self.mode = mode }
    private var floorAge = 0.080
    private var late = 0
    private var lastReceipt: Double?
    private var cadence = TextPacer()

    var limited: Bool { cadence.limited }

    mutating func receipt(at time: Double, age: Double, bytes: Int) {
        guard age.isFinite, age >= 0, bytes > 0 else { return }
        if let lastReceipt, time - lastReceipt > 3 { late = 0 }
        lastReceipt = time
        floorAge = min(floorAge, age)
        late = age - floorAge >= 0.085 && bytes >= 8192 ? late + 1 : 0
        if limited { cadence.receipt(at: time, age: age) }
        if mode.caps && (late >= 2 || (bytes >= 64 * 1024 && age >= floorAge + 0.180)) {
            cadence.slow()
        }
    }

    /// AgeBudget expires missing receipts first. Never extend the one-second
    /// probe boundary. A new receipt can release the pending image immediately.
    mutating func delay(at time: Double, pending: (time: Double, bytes: Int)?) -> Double {
        let age = pending.map { max(0, time - $0.time) }
        if let pending, let age, pending.bytes >= 48 * 1024 {
            if mode.caps, age >= floorAge + 0.110 { cadence.slow() }
            if mode.holds, age >= min(0.045, floorAge + 0.012), age < 1 {
                return min(0.05, 1 - age)
            }
        }
        return cadence.delay(at: time, pendingAge: age)
    }

    mutating func submitted(at time: Double) { cadence.submitted(at: time) }
}

/// Policy for one single-receiver Desktop encoder. All times in host monotonic seconds.
/// No viewer clock, desktop lock state, synthetic probes or preset link speeds are inputs.
enum StreamTier: String, Sendable {
    case full, balanced, compact

    func target(_ configured: Int) -> Int {
        switch self {
        case .full: return configured
        case .balanced: return min(configured, 8_000_000)
        case .compact: return min(configured, 750_000)
        }
    }

    var level: Int { self == .full ? 0 : self == .balanced ? 1 : 2 }
    init(level: Int) { self = level == 1 ? .balanced : level == 2 ? .compact : .full }
}

struct AdaptiveRate {
    let tier: StreamTier
    private var quietProof: Double?
    private var stepProof: Double?
    private var deliveries: [Double] = []

    /// The desktop may keep repainting after a scroll (caret, clock, cursor).
    /// Consider only distinct, drained receipts from this encoder generation.
    /// The caller validates the stamp against AgeBudget before this point.
    mutating func delivered(at now: Double, age: Double, bytes: Int, drained: Bool,
                            configured: Int) -> StreamTier? {
        guard tier != .full, now.isFinite, age.isFinite, age >= 0, age <= 0.035,
              configured > 0 else {
            deliveries.removeAll(keepingCapacity: true)
            return nil
        }
        guard drained, age >= 0.001, bytes >= 3072,
              Double(bytes) * 8 >= Double(max(4_000_000, configured)) * age else { return nil }
        // At most 26 timestamps. A burst of frames is not sustained delivery.
        if let last = deliveries.last, now - last < 0.1 { return nil }
        deliveries.removeAll { now - $0 > 2.5 }
        deliveries.append(now)
        guard deliveries.count >= 3, let first = deliveries.first, now - first >= 0.5 else { return nil }
        deliveries.removeAll(keepingCapacity: true)
        return .full
    }

    /// Reduced keyframes can be smaller than the fast path's 8 KiB floor.
    /// Only explore the next tier, after two independent low-latency ACKs
    /// with a drained send queue. This is not a link capacity estimate.
    mutating func quietStep(at now: Double, age: Double, bytes: Int, quiet: Bool,
                            configured: Int) -> StreamTier? {
        let required = tier == .compact ? 1_500_000 : max(4_000_000, configured)
        guard tier != .full, quiet, now.isFinite, (0.001...0.035).contains(age),
              bytes >= 3072, configured > 0,
              Double(bytes) * 8 >= Double(required) * age else {
            stepProof = nil
            return nil
        }
        if let prior = stepProof {
            let spacing = now - prior
            if spacing < 0.30 { return nil }
            if spacing <= 2.5 {
                stepProof = nil
                return tier == .compact ? .balanced : .full
            }
        }
        stepProof = now
        return nil
    }
    private var late = 0
    private var healthySince: Double?
    private var useful = 0
    private var lastSample: Double?
    private var floorAge = 0.080

    init(_ tier: StreamTier) { self.tier = tier }

    // Keep at most one large transmission in progress once ACKs start to lag.
    // Never bypass the older gate's one-second retry or five-second expiry.
    func holdLarge(age: Double, bytes: Int) -> Bool {
        tier != .compact && bytes >= 48 * 1024 && age >= min(0.045, floorAge + 0.012) && age < 1
    }

    func earlyDrop(age: Double, bytes: Int) -> Bool {
        tier != .compact && bytes >= 48 * 1024 && age >= floorAge + 0.110
    }

    // Only for a raw capture stream that has actually gone quiet. Two spaced,
    // independently acknowledged pictures must demonstrate spare bandwidth.
    mutating func quietReceipt(at now: Double, age: Double, bytes: Int, quiet: Bool) -> StreamTier? {
        guard tier != .full, quiet, bytes >= 8192, age >= 0, age < 0.065,
              Double(bytes) * 8 >= 25_000_000 * max(0.001, age) else {
            quietProof = nil
            return nil
        }
        if let prior = quietProof, (0.3...2.5).contains(now - prior) { return .full }
        quietProof = now
        return nil
    }

    /// A growing backlog while the next repaint is waiting. Only after the
    /// receiver has demonstrated support. Avoid waiting for a second slow ACK.
    func pressure(age: Double, bytes: Int) -> StreamTier? {
        guard tier != .compact, bytes >= 64 * 1024, age >= 0.180 + floorAge else { return nil }
        return .compact
    }

    mutating func receipt(at now: Double, age: Double, bytes: Int) -> StreamTier? {
        guard age.isFinite, age >= 0, bytes > 0 else { return nil }
        if let lastSample, now - lastSample > 3 {
            healthySince = nil
            useful = 0
            late = 0
        }
        lastSample = now
        floorAge = min(floorAge, age)
        let extra = age - floorAge
        if let drop = pressure(age: age, bytes: bytes) { return drop }
        late = extra >= 0.085 && bytes >= 8192 ? late + 1 : 0
        if late >= 2 && tier != .compact {
            return tier == .full ? .balanced : .compact
        }
        guard tier != .full else { return nil }
        // Bytes / ACK time is a conservative delivery signal, not link capacity.
        // Small deltas can demonstrate congestion but cannot prove spare bandwidth.
        let rate = Double(bytes) * 8 / max(age, 0.001)
        let needed = tier == .compact ? 8_000_000.0 : 22_000_000.0
        if extra > 0.050 || (bytes >= 8192 && rate < needed * 0.70) {
            healthySince = nil
            useful = 0
        } else if bytes >= 8192 && rate >= needed {
            if healthySince == nil { healthySince = now }
            useful += 1
            if let start = healthySince, now - start >= 2, useful >= 3 {
                return tier == .compact ? .balanced : .full
            }
        }
        return nil
    }
}

/// Same count, duration and byte bounds as the 7470 desktop. Refinement
/// reuses the encoder's last buffer, without retaining another 5K surface.
struct IdleRefinement {
    private(set) var count = 0
    private var bytes = 0
    private var last = -Double.infinity
    mutating func charge(_ n: Int) { if count > 0 { bytes += max(0, n) } }
    mutating func record(at t: Double) { last = t; count += 1 }
    func canContinue(elapsed: Double, low: Bool) -> Bool {
        elapsed < (low ? 2.5 : 1.6) && count < (low ? 4 : 9) && bytes < 1_500_000
    }
    func ready(at t: Double, since capture: Double, low: Bool) -> Bool {
        canContinue(elapsed: t - capture, low: low) && t - capture >= (low ? 0.40 : 0.16)
            && t - last >= (low ? 0.40 : 0.09)
    }
}

/// A quiet reduced desktop can outlast the four quick samples. Space normal
/// retries from the latest transmitted frame or probe, whichever was later.
struct QuietRecovery {
    private var previous: Double?
    private var fastCount = 0
    private var lastRequest: Double?

    mutating func captured(at t: Double) {
        if let previous, t - previous < 0.4 { fastCount = 0 }
        previous = t
    }

    mutating func next(at t: Double, sent: Double, quick: Bool) -> Double? {
        guard let previous, sent > 0 else { return nil }
        let since = max(sent, lastRequest ?? sent)
        if quick && fastCount < 4 && t - previous >= 0.40 && t - since >= 0.40 {
            fastCount += 1
        } else if t - since < 1.5 { return nil }
        lastRequest = t
        return t
    }
}
