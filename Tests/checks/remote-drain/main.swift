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
