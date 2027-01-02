import AppKit
@testable import MacClient
import StreamProtocol
import XCTest

final class InputSourceShortcutTests: XCTestCase {
    private func entry(_ modifiers: NSEvent.ModifierFlags, enabled: Bool = true) -> [String: Any] {
        ["enabled": enabled, "value": ["type": "standard", "parameters": [32, 49, Int(modifiers.rawValue)]] as [String: Any]]
    }

    func testItIsThisMacsOwn() throws {
        let keys = try XCTUnwrap(InputSourceShortcut.Keys(entry([.control, .option])))
        XCTAssertTrue(keys.match(49, [.control, .option, .capsLock]))
        XCTAssertFalse(keys.match(49, [.control]))
        XCTAssertFalse(keys.match(49, [.control, .option, .shift]))
        XCTAssertFalse(keys.match(36, [.control, .option]))
    }

    func testOneThatIsOffStaysWithMacOS() {
        XCTAssertNil(InputSourceShortcut.Keys(entry([.control], enabled: false)))
        XCTAssertNil(InputSourceShortcut.Keys(entry([.shift])), "a plain or shifted key types")
        XCTAssertNil(InputSourceShortcut.Keys(nil))
    }

    func testAChosenShortcutStandsInForThisMacs() {
        XCTAssertEqual(InputSourceShortcut.Choice.controlSpace.keys?.match(49, [.control]), true)
        XCTAssertEqual(InputSourceShortcut.Choice.controlSpace.keys?.match(49, [.control, .option]), false)
        XCTAssertEqual(InputSourceShortcut.Choice.controlOptionSpace.keys?.match(49, [.control, .option]), true)
        XCTAssertNil(InputSourceShortcut.Choice.off.keys)
    }

    func testTheLockIsSaid() {
        XCTAssertNil(SessionNotice.words(locked: false, offConsole: false, paired: true))
        XCTAssertEqual(SessionNotice.words(locked: true, offConsole: false, paired: true), "Mac locked · Keyboard and mouse")
        XCTAssertEqual(SessionNotice.words(locked: true, offConsole: false, paired: false), "Mac locked · View only")
        XCTAssertEqual(SessionNotice.words(locked: true, offConsole: true, paired: true), "Another session is active · View only")
    }

    /// A pinch stays where it began, whatever the pointer does, and always ends.
    func testAPinchKeepsItsPlaceAndEnds() {
        var pinch = NativePinch(.magnify)
        let p = CGPoint(x: 0.25, y: 0.75)
        let began = InputEvent.magnify(.began, x: p.x, y: p.y, amount: 0), end = InputEvent.magnify(.ended, x: p.x, y: p.y, amount: 0)
        XCTAssertEqual(pinch.take(.began, at: p, delta: 0), [began])
        XCTAssertEqual(pinch.take(.changed, at: .zero, delta: 0.1), [.magnify(.changed, x: p.x, y: p.y, amount: 0.1)])
        XCTAssertEqual(pinch.take(.changed, at: nil, delta: -0.2), [.magnify(.changed, x: p.x, y: p.y, amount: -0.2)])
        XCTAssertEqual(pinch.take(.cancelled, at: nil, delta: 1), [end])
        XCTAssertNil(pinch.finish())
        XCTAssertTrue(pinch.take(.changed, at: p, delta: 0.1).isEmpty)
        XCTAssertTrue(pinch.take(.began, at: nil, delta: 0.1).isEmpty, "one that begins off the picture is nobody's")
        var turn = NativePinch(.rotate)
        XCTAssertEqual(turn.take(.began, at: p, delta: 5), [.rotate(.began, x: p.x, y: p.y, degrees: 0), .rotate(.changed, x: p.x, y: p.y, degrees: 5)])
        XCTAssertEqual(turn.finish(), .rotate(.ended, x: p.x, y: p.y, degrees: 0))
    }
}
