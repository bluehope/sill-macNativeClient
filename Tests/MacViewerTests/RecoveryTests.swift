import XCTest
@testable import MacViewerKit

final class RecoveryTests: XCTestCase {
    func testProgressAndEpoch() {
        var r = MediaRecovery()
        r.admitted(3)
        for tick in 0..<100 {
            XCTAssertEqual(r.check(generation: 1, latest: Double(3).bitPattern, now: Double(tick)), .none)
        }
        XCTAssertEqual(r.check(generation: 1, latest: 4, now: 101), .request)
        XCTAssertEqual(r.check(generation: 1, latest: 5, now: 102), .none)
        XCTAssertEqual(r.check(generation: 2, latest: 6, now: 110), .none)
        r.admitted(7)
        XCTAssertEqual(r.check(generation: 2, latest: Double(7).bitPattern, now: 120), .none)
    }

    func testOnlyAnAlignedGenerationCanSkipGrace() {
        var r = MediaRecovery()
        r.admitted(1)
        let first = Double(1).bitPattern
        let lost = Double(2).bitPattern
        XCTAssertEqual(r.check(generation: 1, latest: lost, now: 0), .none)
        XCTAssertEqual(r.check(generation: 1, latest: lost, now: 0.5), .none)
        XCTAssertEqual(r.check(generation: 1, latest: first, now: 1), .none)
        XCTAssertEqual(r.check(generation: 2, latest: lost, now: 1.5), .none)
        XCTAssertEqual(r.check(generation: 2, latest: lost, now: 2.25), .request)
        r.admitted(2)
        XCTAssertEqual(r.check(generation: 2, latest: lost, now: 2.5), .none)
        XCTAssertEqual(r.check(generation: 2, latest: 0, now: 3), .none)
        XCTAssertEqual(r.check(generation: 2, latest: first, now: 3.5), .none)
    }

    func testBlockedRepairRemainsPendingUnlessVideoAdvances() {
        var r = MediaRecovery()
        r.admitted(1)
        let missing = Double(2).bitPattern
        XCTAssertEqual(r.check(generation: 1, latest: Double(1).bitPattern, now: 0), .none)
        XCTAssertEqual(r.check(generation: 1, latest: missing, now: 0.5, canRequest: false), .none)
        var deferred = r
        XCTAssertTrue(deferred.takeDeferredRequest())
        XCTAssertFalse(deferred.takeDeferredRequest())
        XCTAssertEqual(deferred.check(generation: 1, latest: missing, now: 1), .none)
        var changed = r
        XCTAssertEqual(changed.check(generation: 2, latest: missing, now: 1), .none)
        XCTAssertFalse(changed.takeDeferredRequest())
        var healed = r
        healed.admitted(2)
        XCTAssertFalse(healed.takeDeferredRequest())
        XCTAssertEqual(healed.check(generation: 1, latest: missing, now: 1), .none)
        XCTAssertEqual(r.check(generation: 1, latest: missing, now: 1), .request)
        XCTAssertEqual(r.check(generation: 1, latest: missing, now: 1.5), .none)
    }

    func testConfirmedLossHasOneRequestAndBoundedEscalation() {
        var r = MediaRecovery()
        r.admitted(3)
        XCTAssertEqual(r.check(generation: 9, latest: Double(3).bitPattern, now: 0), .none)
        r.admitted(4)
        let actions = (1...20).map {
            r.check(generation: 9, latest: Double(5).bitPattern, now: Double($0)/2)
        }
        XCTAssertEqual(actions[0], .request)
        XCTAssertEqual(actions[6], .resume)
        XCTAssertEqual(actions[14], .reconnect)
        XCTAssertEqual(actions.filter { $0 != .none }, [.request, .resume, .reconnect])
        r.admitted(6)
        for tick in 1...120 {
            XCTAssertEqual(r.check(generation: 9, latest: Double(6).bitPattern, now: 10 + Double(tick)/2), .none)
        }
    }

    func testLostFinalPictureEvenWhenSenderIsNowStill() {
        var r = MediaRecovery()
        let steps = (0..<30).map { r.check(generation: 1, latest: 9, now: Double($0)) }
        XCTAssertEqual(steps.filter { $0 != .none }, [.request, .resume, .reconnect])
        r.admitted(10)
        XCTAssertEqual(r.check(generation: 1, latest: Double(10).bitPattern, now: 50), .none)
        XCTAssertEqual(r.check(generation: 1, latest: 0, now: 70), .none)
    }
}

extension RecoveryTests {
    func testEncoderRestartAfterReselectDoesNotRearmRetries() {
        var r = MediaRecovery()
        r.admitted(11)
        XCTAssertEqual(r.check(generation: 1, latest: 12, now: 0), .none)
        XCTAssertEqual(r.check(generation: 1, latest: 13, now: 1), .request)
        XCTAssertEqual(r.check(generation: 1, latest: 14, now: 3), .resume)
        // After our own reselect the sender first reports zero, then a new epoch.
        XCTAssertEqual(r.check(generation: 2, latest: 0, now: 4), .none)
        XCTAssertEqual(r.check(generation: 2, latest: 15, now: 5), .none)
        var recovered = r
        recovered.admitted(16)
        XCTAssertEqual(recovered.check(generation: 2, latest: Double(16).bitPattern, now: 20), .none)
        XCTAssertEqual(r.check(generation: 3, latest: 0, now: 7), .reconnect)
        XCTAssertEqual(r.check(generation: 4, latest: 17, now: 20), .none)
        r = MediaRecovery()  // A real source switch, transport change or lock forgets the old repair.
        XCTAssertEqual(r.check(generation: 1, latest: 0, now: 21), .none)
        XCTAssertEqual(r.check(generation: 1, latest: 0, now: 50), .none)
    }
}

#if DEBUG
import AVFoundation
import StreamProtocol

extension RecoveryTests {
    @MainActor
    func testKeyRequestSpacingFollowsPresentation() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { _ in }
        func replay(_ kind: StreamMessageKind, _ data: Data, key: Bool = false) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: key, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macVideoLab = 1
        list.desktopDisplays = 2
        list.desktopDisplay = 1
        let first = try hevcSample(width: 1024, height: 512)
        let resized = try hevcSample(width: 640, height: 400)
        try replay(.windowList, Wire.encode(list))
        XCTAssertEqual(viewer.testKeyRequestSpacing, 2)
        try replay(.parameterSets, first.0.encoded())
        XCTAssertEqual(viewer.testKeyRequestSpacing, 1.25)
        viewer.frameControl(true)
        XCTAssertEqual(viewer.testKeyRequestSpacing, 0.35)
        viewer.frameControl(false)
        try replay(.frame, first.1)
        XCTAssertEqual(viewer.testKeyRequestSpacing, 1.25)
        try replay(.frame, first.1, key: true)
        XCTAssertEqual(viewer.testKeyRequestSpacing, 2)
        try replay(.parameterSets, resized.0.encoded())
        XCTAssertEqual(viewer.testKeyRequestSpacing, 2)
        list.desktopDisplay = 2
        try replay(.windowList, Wire.encode(list))
        try replay(.parameterSets, resized.0.encoded())
        XCTAssertEqual(viewer.testKeyRequestSpacing, 1.25)
        try replay(.frame, resized.1, key: true)
        XCTAssertEqual(viewer.testKeyRequestSpacing, 2)
        viewer.replayDisconnect()
        XCTAssertEqual(viewer.testKeyRequestSpacing, 2)
    }

    @MainActor
    func testReselectInsideKeyRequestCooldown() throws {
        // Delay the first progress reply, then deliver the next one inside
        // the 2 s cooldown. A suppressed request must not cancel reselect.
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { _ in }
        viewer.testMedia(.pass)
        func replay(_ kind: StreamMessageKind, _ data: Data) throws {
            let message = StreamMessage(kind: kind, timestamp: 1, isKeyframe: false, payload: data)
            let head = try XCTUnwrap(StreamMessage.parseHeader(message.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(head, data)
        }
        var list = WindowList(macName: "Test", windows: [], active: .desktop)
        list.macProgress = true
        try replay(.windowList, Wire.encode(list))
        var sent = [StreamMessageKind]()
        viewer.inspectReplaySend = { sent.append($0) }
        let stamp = [UInt64(1).bigEndian, Double(12).bitPattern.bigEndian].withUnsafeBytes { Data($0) }
        try replay(.macProgress, stamp)
        RunLoop.current.run(until: Date().addingTimeInterval(2.3))
        try replay(.macProgress, stamp)
        RunLoop.current.run(until: Date().addingTimeInterval(0.9))
        try replay(.macProgress, stamp)
        let counts = viewer.mediaCounters
        XCTAssertEqual([counts.repairRequests, counts.reselections], [1, 1])
        XCTAssertEqual(sent.filter { $0 == .selectSource }.count, 1)
        XCTAssertEqual(sent.filter { $0 == .keyframeRequest }.count, 1)
        XCTAssertEqual(counts.requests, 1)
        XCTAssertEqual(counts.rateLimited, 1)
        XCTAssertGreaterThan(counts.limitedInterval, 0)
        XCTAssertLessThan(counts.limitedInterval, 2)
        print("Short retry interval sent=\(counts.requests) limited=\(counts.rateLimited) gap=\(counts.limitedInterval)")
    }
}
#endif
