import Foundation

/// One opportunity per actual backlog drop, owned by the server queue.
/// A newer drop gets a different ticket. A scheduled check never owns a client.
final class DrainRecovery {
    enum Decision: Equatable {
        case waitForDrain, checkAfter(TimeInterval), request
    }

    private(set) var scheduled = false
    private var consumed = false

    func decide(idle: Bool, alone: Bool, elapsed: TimeInterval) -> Decision {
        guard !consumed, !scheduled, idle, alone, elapsed >= 0 else { return .waitForDrain }
        // Bound repeated loss on a constrained link, even for an empty queue.
        let delay = 0.65 - elapsed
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
