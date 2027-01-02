import Foundation

@main struct Check {
    @MainActor static func main() async {
        let gate = LoginKeyGate()
        var result = [Int]()
        var last: UInt64 = 0
        for edge in 0..<40 {
            await gate.deliver(while: { true }) {
                let now = DispatchTime.now().uptimeNanoseconds
                precondition(now - last >= LoginKeyGate.gap)
                result.append(edge)
                if edge == 10 { try? await Task.sleep(nanoseconds: 15_000_000) }
                last = DispatchTime.now().uptimeNanoseconds
            }
        }
        precondition(result == Array(0..<40))
        await gate.deliver(while: { false }) { fatalError("detached peer") }
        let cancelled = Task { @MainActor in
            await gate.deliver(while: { true }) { fatalError("cancelled delivery") }
        }
        cancelled.cancel()
        await cancelled.value
        print("40 edges in order, minimum separation, invalidation and cancellation passed")
    }
}
