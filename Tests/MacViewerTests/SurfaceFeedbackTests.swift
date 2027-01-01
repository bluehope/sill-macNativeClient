import XCTest
import StreamProtocol
@testable import MacViewerKit

final class SurfaceFeedbackTests: XCTestCase {
    func testTwoScreensAndWindows() {
        let five = MacSurface(slot: 1, width: 5120, height: 2880)
        let four = MacSurface(slot: 2, width: 3840, height: 2160, motion: true)
        let app = MacSurface(window: 1, width: 0, height: 0)
        XCTAssertTrue(MacSurface.valid([five, four, app]))
        XCTAssertFalse(MacSurface.valid([four, five, four]))
        XCTAssertNotEqual(five.key, app.key)
        XCTAssertNotEqual(five.motion, four.motion)
        XCTAssertFalse(MacSurface.valid([MacSurface(window: 1, slot: 1, width: 5120, height: 2880)]))
        let group = (1...6).map { MacSurface(slot: UInt32($0), width: 2560, height: 1440) }
        XCTAssertTrue(MacSurface.valid(group))
        XCTAssertFalse(MacSurface.valid(group + [app]))
        XCTAssertEqual(MacSurface.supportedSlots(nil), 2)
        XCTAssertEqual(MacSurface.supportedSlots(10), 6)
        XCTAssertFalse(MacSurface.valid([MacSurface(slot: 7, width: 5120, height: 2880)]))
        XCTAssertFalse(MacSurface.valid([MacSurface(slot: 1, width: Int.max, height: 2880)]))
        XCTAssertFalse(MacSurface.valid((1...4).map { MacSurface(window: $0, width: 0, height: 0) }))
    }

    func testPacketTruncation() throws {
        let frame = SurfacePacket(key: UInt64.max, config: Data([1, 2]), frame: Data([3]))
        let data = frame.encode()
        let parsed = try XCTUnwrap(SurfacePacket(data))
        XCTAssertEqual(parsed.key, frame.key)
        XCTAssertEqual(parsed.config, frame.config)
        XCTAssertEqual(parsed.frame, frame.frame)
        for n in 0..<data.count { XCTAssertNil(SurfacePacket(data.prefix(n))) }
        XCTAssertNil(SurfacePacket(Data(repeating: 255, count: 20)))
    }

    func testQualityCountersAndReportSize() throws {
        let a = RenderCounters(frames: 17, dropped: 1, corrupt: 0, delay: 2)
        let b = RenderCounters(frames: 37, dropped: 4, corrupt: 0, delay: 3)
        let report = try XCTUnwrap(RenderReport(previous: a, current: b))
        XCTAssertEqual(report.delayMS, 50)
        XCTAssertEqual(report.dropped, 3)
        XCTAssertNil(RenderReport(previous: b, current: a))
        XCTAssertNil(RenderReport(previous: b, current: b))
        let bytes = StreamMessage(kind: .macQoE, timestamp: 0, isKeyframe: false,
                                  payload: Wire.encode(report)).serialized().count
        var totals = RendererObservations()
        for _ in 0..<3 { totals.record(report, bytes: bytes) }
        XCTAssertEqual(totals.messages, 3)
        XCTAssertEqual(totals.wireBytes, 3 * (StreamMessage.headerLength + Wire.encode(report).count))
        XCTAssertEqual(totals.latest, report)
    }

    func testCacheMissFallsBackAndChangedPixelsInvalidate() throws {
        let region = Focus(x: 0, y: 0, width: 5120, height: 2880)
        var raw = Data(repeating: 37, count: Detail.byteCount)
        let patch = TextPatch(region: region, bgra: raw)
        let packet = try XCTUnwrap(patch.encoded())
        var sender = TextRegionCache(), receiver = TextRegionCache()
        sender.remember(patch, stamp: 3, packet: packet)
        let reference = try XCTUnwrap(sender.reference(patch))
        XCTAssertLessThan(reference.count, packet.count)
        XCTAssertNil(receiver.resolve(reference))
        let full = try XCTUnwrap(sender.resend(reference))
        let decoded = try XCTUnwrap(TextPatch.decode(full, stamp: 4))
        XCTAssertEqual(decoded.bgra, raw)
        receiver.remember(decoded, stamp: 3)
        XCTAssertEqual(receiver.resolve(reference)?.bgra, raw)
        XCTAssertNil(sender.reference(TextPatch(region: Focus(x: 1, y: 0, width: 5120, height: 2880), bgra: raw)))
        raw[0] ^= 1
        XCTAssertNil(sender.reference(TextPatch(region: region, bgra: raw)))
        XCTAssertNil(sender.resend(Data()))
    }
}

extension SurfaceFeedbackTests {
    func testCongestedSurfaceWaitsForOneFreshKey() {
        var first = SurfaceContinuity()
        var second = SurfaceContinuity()
        XCTAssertEqual(first.admit(key: true, space: true), .send)
        XCTAssertEqual(first.admit(key: false, space: false), .schedule)
        XCTAssertEqual(second.admit(key: true, space: true), .send)
        for _ in 0..<100 {
            XCTAssertEqual(first.admit(key: false, space: true), .skip)
            XCTAssertEqual(second.admit(key: false, space: true), .send)
        }
        XCTAssertTrue(first.retry())
        XCTAssertFalse(first.retry())
        XCTAssertEqual(first.admit(key: true, space: false), .schedule)
        XCTAssertEqual(first.admit(key: true, space: true), .send)
        XCTAssertFalse(first.retry())
        XCTAssertEqual(first.admit(key: false, space: true), .send)
    }
}
