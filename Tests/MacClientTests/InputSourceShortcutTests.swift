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
}
