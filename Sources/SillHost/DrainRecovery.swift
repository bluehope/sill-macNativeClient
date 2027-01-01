import Foundation

/// One opportunity per actual backlog drop, owned by the server queue.
/// A newer drop gets a different ticket. A scheduled check never owns a client.
final class DrainRecovery {
    enum Decision: Equatable {
        case waitForDrain, checkAfter(TimeInterval), request
    }

    private(set) var scheduled = false
    private var consumed = false

    func decide(idle: Bool, alone: Bool, elapsed: TimeInterval, minimumSpacing: TimeInterval = 0.65) -> Decision {
        guard !consumed, !scheduled, idle, alone, elapsed >= 0 else { return .waitForDrain }
        // Bound repeated loss on a constrained link, even for an empty queue.
        let delay = minimumSpacing - elapsed
        if delay > 0 {
            scheduled = true
            return .checkAfter(delay)
        }
        consumed = true
        return .request
    }

    func wake() { scheduled = false }
}

/// One replacement opportunity when a recovery keyframe is itself withheld.
/// A paused picture, stream switch or successful key must disarm it.
struct FinalKeyRetry {
    private var armed = false
    mutating func begin() { armed = true }
    mutating func end() { armed = false }
    mutating func take() -> Bool {
        defer { armed = false }
        return armed
    }
}



/// Per-client state, confined to StreamServer.queue. Never retains pixel or frame data.
/// Used only for a single remote viewer. The stream's first frame, local viewers
/// and mixed sessions keep PR #66's admission and recovery rules.
struct RemoteRecovery {
    static let burstBytes = 1024 * 1024
    static let burstSeconds = 0.065
    static let burstFrames = 4
    static let minimumSpacing = 0.300
    static let maximumSpacing = 2.0
    private var pressureSince: TimeInterval?
    private var recoveredAt: TimeInterval?
    private(set) var spacing = minimumSpacing

    /// Only defer an existing drop decision. Cap the extra delta chain, including
    /// this packet. Large I-frames are accounted separately by StreamServer.
    mutating func allowBurst(overBudget: Bool, pending: Int, incoming: Int,
                             deltas: Int, now: TimeInterval) -> Bool {
        guard overBudget else {
            pressureSince = nil
            return false
        }
        let start = pressureSince ?? now
        pressureSince = start
        return now >= start && now - start < Self.burstSeconds
            && deltas < Self.burstFrames && pending >= 0
            && incoming <= Self.burstBytes - pending
    }

    /// If the last recovery was immediately overwhelmed, back off. A healthy
    /// interval or a fresh stream earns a fast first recovery again.
    mutating func dropped(at now: TimeInterval) {
        pressureSince = nil
        if let last = recoveredAt, now - last < 0.8 {
            spacing = min(Self.maximumSpacing, spacing * 2)
        } else {
            spacing = Self.minimumSpacing
        }
    }

    mutating func recovered(at now: TimeInterval) {
        pressureSince = nil
        recoveredAt = now
    }

    func due(now: TimeInterval, lastRequest: TimeInterval, lastKey: TimeInterval) -> Bool {
        now - max(lastRequest, lastKey) >= spacing
    }
}
