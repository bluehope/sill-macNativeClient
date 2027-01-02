import AppKit
@testable import MacClient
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
}
