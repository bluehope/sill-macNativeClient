import XCTest
import StreamProtocol

final class MacNegotiationTests: XCTestCase {
    private let kinds = (200...209).compactMap { StreamMessageKind(rawValue: UInt8($0)) }
    private func expect(_ replies: MacReplies, _ allowed: [StreamMessageKind], line: UInt = #line) {
        XCTAssertEqual(kinds.count, 10)
        XCTAssertEqual(kinds.filter { replies.allows($0) }, allowed, line: line)
        XCTAssertTrue(replies.allows(.frame), line: line)
        XCTAssertTrue(replies.allows(.fileTransfer), line: line)
    }

    func testViewerRequestTable() {
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        func allowed() -> [StreamMessageKind] { kinds.filter { list.acceptsMacRequest($0, version: 1) } }
        XCTAssertEqual(kinds.count, 10)
        XCTAssertTrue(allowed().isEmpty)
        list.macFeedback = true
        list.macVideoLab = 2
        XCTAssertTrue(allowed().isEmpty)
        list.macVideoLab = 1
        XCTAssertEqual(allowed(), [.macReceipt, .macTextMiss])
        list.macQoEObservation = true
        XCTAssertEqual(allowed(), [.macReceipt, .macQoE, .macTextMiss])
        list.locked = true
        XCTAssertFalse(allowed().contains(.macQoE))
        list.locked = nil
        list.offConsole = true
        XCTAssertFalse(allowed().contains(.macQoE))
        list.offConsole = nil
        list.macFeedback = nil
        XCTAssertEqual(allowed(), [.macReceipt])
        list.macVideoLab = nil
        list.macSurfaces = true
        XCTAssertEqual(allowed(), [.macSurfaces, .macSurfaceInput])
        list.macSurfaces = nil
        list.macProgress = true
        XCTAssertEqual(allowed(), [.macProgress])
        list.macProgress = false
        list.macFileDrag = true
        XCTAssertEqual(allowed(), [.macFileDrag])
        list.macFileDrag = false
        XCTAssertTrue(allowed().isEmpty)
    }

    func testUnsolicitedDragNeedsItsOwnOptIn() throws {
        for files in [nil, 0, FilePolicy.deviceTakes] {
            for drag in [nil, false, true] as [Bool?] {
                var hello = Hello(device: "Mac")
                hello.files = files
                hello.macFileDrag = drag
                let message = Wire.encode(hello)
                let actual = try XCTUnwrap(Wire.decode(Hello.self, from: message))
                var replies = MacReplies()
                replies.register(actual)
                expect(replies, drag == true && files == FilePolicy.deviceTakes ? [.macFileDrag] : [])
                if drag == nil { XCTAssertFalse(String(decoding: message, as: UTF8.self).contains("macFileDrag")) }
            }
        }
    }

    func testHostRepliesFollowTheClientsRequests() {
        var replies = MacReplies()
        expect(replies, [])
        let four = MacSurface(slot: 1, width: 3840, height: 2160)
        replies.observe(.macSurfaces, payload: Wire.encode(four))
        replies.observe(.macSurfaces, payload: Wire.encode([four, four]))
        expect(replies, [])
        replies.observe(.macSurfaces, payload: Wire.encode([four]))
        expect(replies, [.macSurfaces, .macSurfaceFrame])
        replies.observe(.macSurfaces, payload: Wire.encode([MacSurface]()))
        expect(replies, [])
        var view = Viewport(width: 1024, height: 512, scale: 2)
        for color in StudioColor.allCases {
            for text in [false, true] {
                for cache in [false, true] {
                    view.macHEVC = color.rawValue
                    view.macText = text
                    view.macCache = cache
                    replies.observe(.viewport, payload: Wire.encode(view))
                    let permitted: [StreamMessageKind] = color == .c444 && text
                        ? (cache ? [.macText, .macTextRef] : [.macText]) : []
                    expect(replies, permitted)
                }
            }
        }
        XCTAssertTrue(MacReplies.answerProgress(Data(), unlocked: true, elapsed: 0.4))
        XCTAssertFalse(MacReplies.answerProgress(Data(), unlocked: false, elapsed: 1))
        XCTAssertFalse(MacReplies.answerProgress(Data([0]), unlocked: true, elapsed: 1))
        XCTAssertFalse(MacReplies.answerProgress(Data(), unlocked: true, elapsed: 0.399))
    }
}
