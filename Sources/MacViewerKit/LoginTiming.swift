import Foundation

/// Numeric observations for one explicit desktop trial. Never accepts input
/// events, screen data, a machine identity, or wall-clock timestamps.
package struct LoginTiming: Encodable, Equatable, Sendable {
    package var lockToSubmissionMS: Int?
    package var unlockToSubmissionMS: Int?
    package var screenVisibleMS: Int?
    package var fieldVisibleMS: Int?
    package var focusVisibleMS: Int?
    package var firstResponseMS: Int?

    package init() {}

    package static func elapsed(_ start: Double, _ end: Double) -> Int? {
        let ms = ((end - start) * 1000).rounded()
        guard end >= start, ms.isFinite else { return nil }
        return Int(exactly: ms)
    }
}

/// Only the first successful desktop keyframe submission following a lock
/// boundary qualifies. Opening the panel midway does not fabricate a boundary.
package final class LoginObserver {
    package enum Phase: Equatable, Sendable { case waiting, locked, unlocked, unavailable }
    typealias Update = @MainActor (Phase, LoginTiming) -> Void

    private let reply: Update
    private var phase: Phase?
    private var since: Double?
    private var value = LoginTiming()

    init(reply: @escaping Update) { self.reply = reply }

    func state(locked: Bool, at time: Double) {
        let next: Phase = locked ? .locked : (phase == .locked || phase == .unlocked ? .unlocked : .waiting)
        guard next != phase else { return }
        if locked { value = LoginTiming() }
        since = phase == nil ? nil : time
        phase = next
        deliver(next)
    }

    func submitted(at time: Double) {
        guard let phase, let since, let ms = LoginTiming.elapsed(since, time) else { return }
        self.since = nil
        if phase == .locked { value.lockToSubmissionMS = ms }
        if phase == .unlocked { value.unlockToSubmissionMS = ms }
        deliver(phase)
    }

    func invalidate() {
        value = LoginTiming()
        since = nil
        phase = nil
        deliver(.unavailable)
    }

    private func deliver(_ phase: Phase) {
        let snapshot = value
        DispatchQueue.main.async { [reply] in reply(phase, snapshot) }
    }
}
