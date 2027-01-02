@testable import MacClient
import XCTest

final class RemoteSizeTests: XCTestCase {
    private let old = CGSize(width: 800, height: 600), new = CGSize(width: 1000, height: 700)

    func testTheOtherMacsResizeIsFollowed() {
        var size = RemoteSize(old)
        XCTAssertNil(size.listed(old, now: 0))
        XCTAssertEqual(size.listed(new, now: 1), new)
    }

    func testAnOldListDoesNotUndoAResizeHere() {
        var size = RemoteSize(old)
        size.ask(new, now: 0)
        XCTAssertNil(size.listed(old, now: 1))
        XCTAssertEqual(size.listed(new, now: 1.5), new)
        size.ask(old, now: 2)
        XCTAssertEqual(size.listed(new, now: 5), new, "the app kept its size")
    }
}
