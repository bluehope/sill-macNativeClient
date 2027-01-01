/// Resolution priority preserves the encoder and its references. During
/// congestion admit at most one fresh desktop picture every 50 ms, waiting
/// for the previous receipt as well. AgeBudget still owns lost-ACK expiry.
struct TextPacer {
    static let cap = 20
    private(set) var limited = false
    private var healthySince: Double?
    private var samples = 0
    private var lastSample: Double?
    private var lastSubmit: Double?

    mutating func submitted(at time: Double) { lastSubmit = time }

    mutating func slow() {
        limited = true
        healthySince = nil
        samples = 0
    }

    /// Small text diffs are good evidence for lifting a cadence restriction.
    /// No minimum byte rate or extra keyframe is required to resume.
    mutating func receipt(at now: Double, age: Double) {
        defer { lastSample = now }
        guard limited else { return }
        guard age.isFinite, age >= 0, age < 0.065 else { slow(); return }
        if let previous = lastSample, now - previous > 0.5 { slow() }
        if healthySince == nil { healthySince = now }
        samples += 1
        if let start = healthySince, now - start >= 0.8, samples >= 6 {
            limited = false
            healthySince = nil
            samples = 0
        }
    }

    func delay(at now: Double, pendingAge: Double?) -> Double {
        guard limited else { return 0 }
        let spacing = lastSubmit.map { max(0, 1 / Double(Self.cap) - (now - $0)) } ?? 0
        if let age = pendingAge, age < 1 {
            // A receipt calls flush immediately. The timer covers a lost receipt.
            return max(spacing, min(0.05, 1 - age))
        }
        return spacing
    }
}
