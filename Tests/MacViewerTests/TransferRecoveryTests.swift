import XCTest
import StreamProtocol
@testable import MacViewerKit

final class TransferRecoveryTests: XCTestCase {
    func testRefusedDragReleasesOnlyItsOwnReservation() throws {
        var sent = [MacDrag]()
        var controls = [FileTransfer]()
        var messages = [String]()
        let pipe = NativeFiles(emit: { kind, data in
            if kind == .macFileDrag, let drag = Wire.decode(MacDrag.self, from: data) { sent.append(drag) }
            if kind == .fileTransfer, let control = FileTransfer.parse(data) { controls.append(control) }
        }, feedback: { messages.append($0) })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([3, 8]).write(to: file)
        let start = MacDrag("begin", id: 912, source: .window(65))
        pipe.offer([file], at: nil, drag: start)
        pipe.handle(.refused(transfer: 913, reason: .rate))
        XCTAssertEqual(sent.map(\.operation), ["begin"])
        pipe.handle(.refused(transfer: 912, reason: .rate))
        XCTAssertTrue(messages.last?.contains("간격") == true)
        pipe.handle(.cancel(transfer: 912, reason: .declined))
        XCTAssertEqual(sent.map(\.operation), ["begin", "cancel"])
        XCTAssertTrue(try XCTUnwrap(sent.last).follows(start))
        pipe.offer([file], at: nil)
        let id = try XCTUnwrap(controls.last?.transfer)
        pipe.handle(.refused(transfer: id, reason: .busy))
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(messages.last?.contains("끝난 뒤") == true)
    }

    func testPickRateLimitIsDistinctFromCancellationAndCanRetry() throws {
        var controls = [FileTransfer]()
        var messages = [String]()
        let pipe = NativeFiles(emit: { kind, bytes in
            if kind == .fileTransfer, let event = FileTransfer.parse(bytes) { controls.append(event) }
        }, feedback: { messages.append($0) })
        for reason in [FileReason.rate, .busy, .declined] {
            pipe.request(into: FileManager.default.temporaryDirectory)
            let id = try XCTUnwrap(controls.last?.transfer)
            pipe.handle(.cancel(transfer: id, reason: reason))
            XCTAssertEqual(messages.last?.contains("취소"), reason == .declined)
        }
        XCTAssertEqual(controls.count, 3)
    }
}
