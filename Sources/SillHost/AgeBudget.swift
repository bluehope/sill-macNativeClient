/// One ordered main stream. Tokens are opaque. All durations use one host monotonic clock.
struct AgeBudget {
    private var pending: [(token: Double, time: Double, bytes: Int)] = []
    private var feedback = false
    private var lastAck = 0.0

    var outstanding: (time: Double, bytes: Int)? {
        guard feedback, let first = pending.first else { return nil }
        return (first.time, pending.reduce(0) { $0 + $1.bytes })
    }

    func size(of token: Double) -> Int { pending.first { $0.token == token }?.bytes ?? 0 }

    mutating func sent(_ token: Double, now: Double, bytes: Int = 0) {
        guard token.isFinite else { return }
        if pending.count == 64 { pending.removeFirst() }
        pending.append((token, now, bytes))
    }

    @discardableResult
    mutating func received(_ token: Double, now: Double) -> Double? {
        guard let i = pending.firstIndex(where: { $0.token == token }) else { return nil }
        let age = now - pending[i].time
        pending.removeFirst(i + 1)
        feedback = true
        lastAck = now
        return age
    }

    // No ACK support: leave 7463 pacing intact. Never hold the last repaint forever.
    mutating func blocked(now: Double, limit: Int = 4) -> Bool {
        guard feedback, let first = pending.first, let last = pending.last else { return false }
        if now - max(lastAck, first.time) >= 5 {
            self = AgeBudget()
            return false
        }
        if now - last.time >= 1 { return false }
        return pending.count >= limit || now - first.time >= 0.100
    }
}
