import Foundation
import CoreMedia
import CoreVideo

/// Replay the real gate with raw buffers, without a capture session or an encoder.
/// Only already-submitted tokens receive simulated receipts.
@main struct CheckAdmission {
    final class Submissions: @unchecked Sendable {
        private let lock = NSLock()
        private var values = [Int64]()
        func push(_ value: Int64) { lock.withLock { values.append(value) } }
        var snapshot: [Int64] { lock.withLock { values } }
    }

    static func exercise(desktop: Bool, preferText: Bool, disable: Bool, expire: Bool) {
        let active = desktop && preferText && ["1", "hold"].contains(ProcessInfo.processInfo.environment["SILL_TEXT_ADMISSION"] ?? "0")
        let frames = Submissions()
        let gate = FramePacer(generation: 8, synthetic: false, desktop: desktop) { _, pts, _ in frames.push(pts.value) }
        var raw: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA, nil, &raw) == kCVReturnSuccess)
        func offer(_ n: Int64) {
            gate.offer(raw!, CMTime(value: n, timescale: 60))
        }
        gate.setEnabled(true, textPriority: preferText)
        gate.sent(1, bytes: 100)
        gate.receipt(1)
        gate.sent(2, bytes: 65536)
        // A delayed large picture blocks a text trial before the base 100 ms timeout.
        Thread.sleep(forTimeInterval: 0.055)
        offer(10)
        offer(11)
        if !active {
            precondition(frames.snapshot == [10, 11], "standard path unexpectedly held")
            return
        }
        precondition(frames.snapshot.isEmpty)
        gate.receipt(404)
        precondition(frames.snapshot.isEmpty)
        if disable { gate.setEnabled(false) }
        else if !expire { gate.receipt(2) }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while frames.snapshot.isEmpty && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.010)
        }
        precondition(frames.snapshot == [11], "only the final captured frame may be released")
        gate.receipt(2)
        Thread.sleep(forTimeInterval: 0.110)
        precondition(frames.snapshot == [11], "a delayed timer or duplicate receipt resubmitted a frame")
    }

    static func main() {
        exercise(desktop: false, preferText: true, disable: false, expire: false)
        exercise(desktop: true, preferText: false, disable: false, expire: false)
        exercise(desktop: true, preferText: true, disable: false, expire: false)
        exercise(desktop: true, preferText: true, disable: true, expire: false)
        exercise(desktop: true, preferText: true, disable: false, expire: true)
        print("PASS live admission gate, latest capture, disable and retry")
    }
}
