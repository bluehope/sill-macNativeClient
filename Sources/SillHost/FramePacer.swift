import Foundation
import CoreVideo
import CoreMedia
import StreamProtocol

/// Only opaque IDs and stage times are logged. Keep host and receiver clocks separate.
enum LabTrace {
    static let enabled = ProcessInfo.processInfo.environment["SILL_LAB_TRACE"] == "1"
        && ProcessInfo.processInfo.environment["SILL_MAC_VIDEO_LAB"] == "1"
    static func emit(_ event: String, _ id: UInt64, _ stamp: Double = 0, _ value: Int = 0) {
        guard enabled else { return }
        print("VideoLab trace", event, ProcessInfo.processInfo.systemUptime, id, stamp, value)
    }
}

/// One generation and one paired receiver. Admission is before compression.
/// ACKs mean the remote display renderer accepted the compressed sample.
/// A late ACK is cumulative, but an unknown timestamp never moves the window.
final class FramePacer: @unchecked Sendable {
    private let lock = NSLock()
    private let timer = DispatchQueue(label: "sill.ack.timeout")
    private let submit: (CVPixelBuffer, CMTime, UInt64) -> Void
    private var budget = AgeBudget()
    // Opt in per desktop encoder. Window streams keep the standard ACK policy.
    static let trial = TextAdmission.Mode(rawValue: ProcessInfo.processInfo.environment["SILL_TEXT_ADMISSION"] ?? "0") ?? .off
    private let desktop: Bool
    private var text: TextAdmission?
    // The old controller receives samples only on a single negotiated desktop.
    // Timers own no surfaces. A stopped encoder rejects any late probe.
    private var adaptive: AdaptiveRate?
    private var idle = IdleRefinement()
    private var lastCapture: Double?
    private var lastSent = 0.0
    private var lastAck = 0.0
    private var scheduled = false
    private var changing = false
    private var refine: ((Bool) -> Bool)?
    private var transition: (@Sendable (StreamTier) -> Void)?
    private var retries = QuietRecovery()
    private var low: Bool { (adaptive?.tier.level ?? 0) > 0 }
    private enum ProbeMode: String { case capped, periodic, staged, delivery }
    private let probeMode = ProbeMode(rawValue: ProcessInfo.processInfo.environment["SILL_QUIET_PROBES"] ?? "") ?? .periodic
    private var targetBits = 0
    private var quick = false
    private var detail = false
    private var limited = false
    func configure(tier: StreamTier?, quick: Bool, detail: Bool, targetBits: Int = 0,
                   refine: @escaping (Bool) -> Bool,
                   transition: @escaping @Sendable (StreamTier) -> Void) {
        lock.withLock {
            guard desktop else { return }
            self.quick = quick && tier != nil
            self.detail = detail
            self.targetBits = targetBits
            if log, self.quick { print("Parity policy", probeMode.rawValue, targetBits) }
            self.refine = refine
            self.transition = transition
            adaptive = tier.map(AdaptiveRate.init)
            retries = QuietRecovery()
            changing = false
            idle = IdleRefinement()
        }
    }
    private func change(_ tier: StreamTier) {
        guard !changing, let transition, adaptive?.tier != tier else { return }
        changing = true
        if log { print("Parity tier", tier.rawValue, now) }
        timer.async { transition(tier) }
    }
    private func scheduleIdle() {
        guard limited, !scheduled, !changing, detail || low else { return }
        scheduled = true
        timer.asyncAfter(deadline: .now() + 0.10) { [weak self] in self?.pollIdle() }
    }
    private func pollIdle() {
        lock.withLock {
            scheduled = false
            guard limited, !changing, let capture = lastCapture else { return }
            let time = now
            if low && probeMode == .capped {
                guard quick, idle.canContinue(elapsed: time - capture, low: true) else { return }
                if latest == nil, lastAck >= lastSent, lastSent > 0, budget.outstanding == nil,
                   idle.ready(at: time, since: capture, low: true), refine?(true) == true {
                    idle.record(at: time)
                    if log { print("Parity low probe", time) }
                }
                scheduleIdle()
                return
            }
            if low {
                if latest == nil, lastAck >= lastSent, lastSent > 0, budget.outstanding == nil,
                   retries.next(at: time, sent: lastSent, quick: quick) != nil {
                    if refine?(true) == true, log { print("Parity low probe", time) }
                }
                scheduleIdle()
                return
            }
            guard detail, idle.canContinue(elapsed: time - capture, low: false) else { return }
            if latest == nil, lastAck >= lastSent, lastSent > 0, budget.outstanding == nil,
               idle.ready(at: time, since: capture, low: false), refine?(false) == true {
                idle.record(at: time)
                if log { print("Parity refine", low, idle.count, time) }
            }
            scheduleIdle()
        }
    }
    private var latest: (CVPixelBuffer, CMTime, UInt64)?
    private var armed = false
    private let log = ProcessInfo.processInfo.environment["SILL_LAB_METRICS"] == "1"
    private var coalesced = 0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    let generation: Int
    private var sequence: UInt64 = 0
    private let synthetic: Bool
    let countAtSend: Bool

    init(generation: Int, synthetic: Bool, desktop: Bool = false, submit: @escaping (CVPixelBuffer, CMTime, UInt64) -> Void) {
        self.generation = generation
        self.synthetic = synthetic
        self.desktop = desktop
        self.submit = submit
        countAtSend = ProcessInfo.processInfo.environment["SILL_LAB_COUNT_AT_SEND"] == "1"
        if log { print("VideoLab accounting", generation, countAtSend ? "send" : "encode") }
    }

    func setEnabled(_ enabled: Bool, textPriority: Bool = false) {
        lock.withLock {
            if !enabled {
                budget = AgeBudget()
                idle = IdleRefinement(); retries = QuietRecovery(); lastCapture = nil; lastAck = 0; lastSent = 0
            }
            let wantsText = enabled && Self.trial != .off && desktop && textPriority
            if wantsText != (text != nil) {
                text = wantsText ? TextAdmission(Self.trial) : nil
                if log { print("Parity text", wantsText, generation) }
            }
            limited = enabled
            drain()
        }
    }

    func sent(_ stamp: Double, bytes: Int) {
        lock.withLock {
            if limited || log {
                lastSent = now
                budget.sent(stamp, now: lastSent, bytes: bytes)
                idle.charge(bytes)
            }
        }
    }

    func receipt(_ stamp: Double) {
        lock.withLock {
            let time = now
            let bytes = budget.size(of: stamp)
            guard let age = budget.received(stamp, now: time) else { return }
            lastAck = time
            if limited, adaptive != nil {
                let quiet = latest == nil && (lastCapture.map { time - $0 >= 0.4 } ?? false)
                let up = quick ? adaptive?.quietReceipt(at: time, age: age, bytes: bytes, quiet: quiet) : nil
                let drained = quiet && budget.outstanding == nil
                if log, low, quick, quiet { print("Parity proof", time, age, bytes, drained) }
                let step = quick && probeMode == .staged && up == nil
                    ? adaptive?.quietStep(at: time, age: age, bytes: bytes, quiet: drained, configured: targetBits)
                    : nil
                var restored = up ?? step
                if quick, low, probeMode == .delivery, restored == nil {
                    restored = adaptive?.delivered(at: time, age: age, bytes: bytes,
                        drained: latest == nil && budget.outstanding == nil, configured: targetBits)
                    if log, restored != nil { print("Parity delivered", time, bytes, age) }
                }
                if let next = restored ?? adaptive?.receipt(at: time, age: age, bytes: bytes) { change(next) }
            }
            let wasLimited = text?.limited
            text?.receipt(at: time, age: age, bytes: bytes)
            if log, wasLimited != text?.limited { print("Parity cap", text?.limited == true, time) }
            if log { print("VideoLab ack \(stamp) \(Int(age * 1e6)) \(coalesced) \(limited ? 1 : 0)") }
            drain()
        }
    }

    func offer(_ buffer: CVPixelBuffer, _ pts: CMTime) {
        lock.withLock {
            var id: UInt64 = 0
            if LabTrace.enabled {
                sequence += 1
                id = (UInt64(generation) << 24) | sequence
                if synthetic { LabMarker.draw(id, in: buffer) }
                LabTrace.emit("capture", id)
            }
            if let pending = latest { coalesced += 1; LabTrace.emit("superseded", pending.2) }
            if detail || low {
                let stamp = now
                if low { retries.captured(at: stamp) }
                lastCapture = stamp
                idle = IdleRefinement()
                scheduleIdle()
            }
            latest = (buffer, pts, id)
            drain()
        }
    }

    private func drain() {
        guard let frame = latest else { return }
        let time = now
        if limited {
            let active = budget.outstanding != nil
            let blocked = budget.blocked(now: time)
            if active, budget.outstanding == nil, adaptive != nil {
                change(.full)
            }
            if active, budget.outstanding == nil, text != nil {
                // Receipt accounting expired. A stale cadence must not survive it.
                text = TextAdmission(Self.trial)
            }
            let wasLimited = text?.limited
            var delay = text?.delay(at: time, pending: budget.outstanding) ?? 0
            if let pending = budget.outstanding, let adaptive {
                let age = time - pending.time
                if let next = adaptive.pressure(age: age, bytes: pending.bytes) { change(next) }
                else if quick, adaptive.earlyDrop(age: age, bytes: pending.bytes) {
                    change(adaptive.tier == .full ? .balanced : .compact)
                }
                if adaptive.holdLarge(age: age, bytes: pending.bytes) { delay = min(0.05, 1 - age) }
            }
            if log, wasLimited != text?.limited { print("Parity cap", text?.limited == true, time) }
            if blocked || delay > 0 {
                if !armed {
                    armed = true
                    let retry = text == nil && adaptive == nil ? 0.100 : (delay > 0 ? max(0.001, delay) : 0.050)
                    timer.asyncAfter(deadline: .now() + retry) { [weak self] in
                        guard let self else { return }
                        self.lock.withLock { self.armed = false; self.drain() }
                    }
                }
                return
            }
            text?.submitted(at: time)
        }
        latest = nil
        LabTrace.emit("admit", frame.2)
        submit(frame.0, frame.1, frame.2)
    }
}
