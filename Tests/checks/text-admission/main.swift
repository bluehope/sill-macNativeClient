// Offline checks. The same ordered stream and timestamps as FramePacer.
var gate = TextAdmission()
gate.receipt(at: 0.02, age: 0.02, bytes: 1000)
precondition(gate.delay(at: 0.15, pending: nil) == 0)
precondition(gate.delay(at: 0.15, pending: (0.10, 49151)) == 0)
precondition(gate.delay(at: 0.15, pending: (0.10, 49152)) > 0)
precondition(!gate.limited)
precondition(gate.delay(at: 0.26, pending: (0.10, 49152)) > 0)
precondition(gate.limited)
precondition(gate.delay(at: 1.11, pending: (0.10, 49152)) == 0)
gate.submitted(at: 1.2)
precondition(abs(gate.delay(at: 1.21, pending: nil) - 0.04) < 0.0001)
precondition(gate.delay(at: 1.26, pending: nil) == 0)
for i in 1...6 { gate.receipt(at: 2 + Double(i) / 20, age: 0.01, bytes: 100) }
precondition(gate.limited)
for i in 1...8 { gate.receipt(at: 3 + Double(i) / 10, age: 0.01, bytes: 100) }
precondition(gate.limited)
gate.receipt(at: 4, age: 0.01, bytes: 100)
precondition(!gate.limited)
gate.receipt(at: 5, age: 0.13, bytes: 9000)
precondition(!gate.limited)
gate.receipt(at: 5.1, age: 0.14, bytes: 9000)
precondition(gate.limited)
var budget = AgeBudget()
for i in 1...6 { budget.sent(Double(i), now: Double(i)/100, bytes: 10_000) }
precondition(!budget.blocked(now: 0.5))
precondition(budget.received(99, now: 0.5) == nil)
precondition(budget.received(1, now: 0.5) != nil)
precondition(budget.outstanding?.bytes == 50_000)
precondition(budget.blocked(now: 0.501))
precondition(!budget.blocked(now: 1.07))
precondition(!budget.blocked(now: 5.51) && budget.outstanding == nil)
print("PASS text admission: hold, 20 fps, recovery, ACK ordering and expiry")

for mode: TextAdmission.Mode in [.off, .hold, .cadence, .both] {
    var split = TextAdmission(mode)
    precondition((split.delay(at: 0.055, pending: (0, 65536)) > 0) == mode.holds)
    _ = split.delay(at: 0.250, pending: (0, 65536))
    precondition(split.limited == mode.caps)
}
var lower = AdaptiveRate(.compact)
precondition(lower.quietReceipt(at: 1.0, age: 0.020, bytes: 100_000, quiet: true) == nil)
precondition(lower.quietReceipt(at: 1.4, age: 0.020, bytes: 100_000, quiet: true) == .full)
precondition(lower.quietReceipt(at: 1.9, age: 0.020, bytes: 100_000, quiet: false) == nil)
var full = AdaptiveRate(.full)
precondition(full.receipt(at: 0.01, age: 0.01, bytes: 9000) == nil)
precondition(full.earlyDrop(age: 0.125, bytes: 65536))
precondition(full.pressure(age: 0.200, bytes: 65536) == .compact)
precondition(StreamTier(level: 1).target(35_000_000) == 8_000_000)
precondition(StreamTier(level: 2).target(35_000_000) == 750_000)
var stop = IdleRefinement()
precondition(!stop.ready(at: 0.15, since: 0, low: false))
precondition(stop.ready(at: 0.20, since: 0, low: false))
stop.record(at: 0.20)
stop.charge(1_500_000)
precondition(!stop.ready(at: 0.5, since: 0, low: false))
for low in [false, true] {
    var refinement = IdleRefinement()
    for i in 1...(low ? 4 : 9) { refinement.record(at: Double(i)/10) }
    precondition(!refinement.canContinue(elapsed: 1, low: low))
}
print("PASS split controls, quiet recovery, pressure and bounded refinement")
var probes = QuietRecovery()
probes.captured(at: 1)
for i in 1...4 {
    let t = 1.0 + Double(i) * 0.41
    precondition(probes.next(at: t, sent: 1, quick: true) == t)
}
probes.captured(at: 3.2)
precondition(probes.next(at: 3.62, sent: 3.2, quick: true) == nil)
precondition(probes.next(at: 4.69, sent: 3.2, quick: true) == nil)
precondition(probes.next(at: 4.71, sent: 3.2, quick: true) != nil)
precondition(probes.next(at: 5, sent: 3.2, quick: true) == nil)
probes.captured(at: 5.1)
probes.captured(at: 5.2)
precondition(probes.next(at: 5.61, sent: 5.2, quick: true) != nil)
precondition(probes.next(at: 6.2, sent: 5.7, quick: false) == nil)
precondition(probes.next(at: 7.3, sent: 5.7, quick: false) != nil)
print("PASS four rapid probes, sparse capture, delayed fallback, new burst, slow-only probe")

for tier: StreamTier in [.compact, .balanced, .full] {
    var rate = AdaptiveRate(tier)
    let size = tier == .compact ? 4096 : 12000
    func probe(_ time: Double, _ age: Double = 0.020, _ bytes: Int? = nil,
               quiet: Bool = true, target: Int = 4_000_000) -> StreamTier? {
        rate.quietStep(at: time, age: age, bytes: bytes ?? size, quiet: quiet, configured: target)
    }
    precondition(probe(1) == nil && probe(1.1) == nil)
    precondition(probe(1.5, quiet: false) == nil && probe(2) == nil)
    precondition(probe(2.5, 0.065) == nil && probe(3) == nil)
    precondition(probe(3.5, 0.003, 2400) == nil && probe(4) == nil)
    precondition(probe(7) == nil && probe(7.5, .nan) == nil && probe(8) == nil)
    precondition(probe(8.41) == (tier == .full ? nil : tier == .compact ? .balanced : .full))
    if tier == .balanced {
        precondition(probe(9, target: 35_000_000) == nil && probe(9.5, target: 35_000_000) == nil)
    }
}
print("PASS quiet tier steps, movement, delayed ACKs, tiny frames, stale samples, full tier and target rate")

for tier: StreamTier in [.compact, .balanced, .full] {
    var rate = AdaptiveRate(tier)
    func ack(_ time: Double, _ age: Double = 0.01, bytes: Int = 6000, drained: Bool = true,
             target: Int = 4_000_000) -> StreamTier? {
        rate.delivered(at: time, age: age, bytes: bytes, drained: drained, configured: target)
    }
    for i in 0...100 { precondition(ack(Double(i) * 0.001) == nil) }
    precondition(ack(0.49) == nil && ack(0.51,0.285) == nil)
    precondition(ack(1) == nil && ack(1.2) == nil)
    precondition(ack(1.51,drained:false) == nil && ack(1.52,bytes:4500) == nil)
    precondition(ack(1.53,target:35_000_000) == nil)
    precondition(ack(4) == nil && ack(4.4) == nil)
    precondition(ack(4.6) == (tier == .full ? nil : .full))
    precondition(ack(4.8) == nil)
}
print("PASS delivery recovery, short burst, congestion, backlog, below target, stale, sufficient evidence")
