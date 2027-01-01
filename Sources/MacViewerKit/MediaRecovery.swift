import Foundation

/// Both stamps come from this connection's ordered HEVC stream. Never compare
/// wall clocks between machines. A matching stamp can stay still indefinitely.
struct MediaRecovery {
    enum Action: Equatable { case none, request, resume, reconnect }
    private var last: UInt64?
    private var generation: UInt64?
    private var synchronized = false
    private var since: Double?
    private var phase = 0

    mutating func admitted(_ token: Double) {
        last = token.bitPattern
        phase = 0
        since = nil
    }

    // Only a confirmed mismatch can outlive the progress callback. Admission,
    // a matching reply, or a stream reset clears it before the next heartbeat.
    mutating func takeDeferredRequest() -> Bool {
        guard synchronized, phase == 0, since != nil else { return false }
        phase = 1
        return true
    }

    mutating func check(generation epoch: UInt64, latest: UInt64, now: Double, canRequest: Bool = true) -> Action {
        // Our own reselect starts a fresh encoder generation, even when
        // the same source remains selected. Only admission, a source/session
        // change or a lock resolves that outstanding repair attempt.
        if phase >= 2, let since {
            if phase == 2 && now - since >= 7 { phase = 3; return .reconnect }
            return .none
        }
        if generation != epoch {
            generation = epoch
            synchronized = false
            since = nil
            phase = 0
        }
        guard latest != 0, latest != last else {
            synchronized = latest != 0
            since = nil
            phase = 0
            return .none
        }
        // Progress follows the frames it describes on the same ordered stream.
        // Keep the initial grace period until this encoder has confirmed a match.
        let since = self.since ?? now
        self.since = since
        let elapsed = now - since
        if phase == 0 && canRequest && (synchronized || elapsed >= 0.75) { phase = 1; return .request }
        if phase == 1 && elapsed >= 3 { phase = 2; return .resume }
        return .none
    }
}
