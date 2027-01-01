import Foundation

let loss = DrainRecovery()
precondition(loss.decide(idle: false, alone: true, elapsed: 6) == .waitForDrain)
precondition(loss.decide(idle: true, alone: false, elapsed: 6) == .waitForDrain)
precondition(loss.decide(idle: true, alone: true, elapsed: -1) == .waitForDrain)
guard case .checkAfter(let delay) = loss.decide(idle: true, alone: true, elapsed: 0.2) else { fatalError() }
precondition(abs(delay - 0.45) < 0.0001)
for _ in 0..<100 {
    precondition(loss.decide(idle: true, alone: true, elapsed: 0.4) == .waitForDrain)
}
loss.wake()
precondition(loss.decide(idle: false, alone: true, elapsed: 0.65) == .waitForDrain)
precondition(loss.decide(idle: true, alone: false, elapsed: 0.8) == .waitForDrain)
precondition(loss.decide(idle: true, alone: true, elapsed: 0.9) == .request)
precondition(loss.decide(idle: true, alone: true, elapsed: 4) == .waitForDrain)
let another = DrainRecovery()
precondition(another.decide(idle: true, alone: true, elapsed: 0.65) == .request)
print("Busy queue, mixed clients, one queued wake, recheck and one-shot recovery passed")
var tail = FinalKeyRetry()
precondition(!tail.take())
tail.begin()
precondition(tail.take() && !tail.take())
tail.begin()
tail.end()
precondition(!tail.take())
print("Bounded final key retry and stream invalidation passed")

var transient = RemoteRecovery()
precondition(transient.allowBurst(overBudget: true, pending: 300_000, incoming: 30_000, deltas: 1, now: 0))
precondition(!transient.allowBurst(overBudget: true, pending: 300_000, incoming: 30_000, deltas: 4, now: 0.02))
precondition(!transient.allowBurst(overBudget: true, pending: 300_000, incoming: 900_000, deltas: 1, now: 0.03))
precondition(!transient.allowBurst(overBudget: true, pending: 300_000, incoming: 30_000, deltas: 1, now: 0.066))
transient.recovered(at: 1)
transient.dropped(at: 1.2)
precondition(transient.spacing == 0.6)
transient.dropped(at: 4)
precondition(transient.spacing == 0.3)
print("PASS 7470 grace bounds and retry backoff")

// A burst of new drops must slow down retries, including when the last key
// arrived after the request. A healthy interval restores the initial spacing.
func checkSpacing(_ state: RemoteRecovery, request: Double, key: Double, expected: Double) {
    let start = max(request, key)
    precondition(!state.due(now: start + expected - 0.0001, lastRequest: request, lastKey: key))
    precondition(state.due(now: start + expected + 0.0001, lastRequest: request, lastKey: key))
}

var repeated = RemoteRecovery()
repeated.dropped(at: 0)
checkSpacing(repeated, request: 0.1, key: 0.2, expected: 0.3)
for (index, delay) in [0.6, 1.2, 2.0, 2.0].enumerated() {
    let accepted = Double(index + 1) * 5
    repeated.recovered(at: accepted)
    repeated.dropped(at: accepted + 0.5)
    checkSpacing(repeated, request: accepted - 0.1, key: accepted, expected: delay)
}
repeated.recovered(at: 25)
repeated.dropped(at: 25.81)
checkSpacing(repeated, request: 25.6, key: 25, expected: 0.3)
print("PASS request and key clocks, reset after recovery, repeated drops and cap")
