@testable import MacClient
import StreamProtocol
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

    func testAnAddedDisplayFitsItsWindow() {
        let display = AddedDisplay(slot: 2, width: 3840, height: 2160)
        func fits(_ width: CGFloat, _ height: CGFloat) -> [Int]? { display.fitted(to: CGSize(width: width, height: height)).map { [$0.width, $0.height] } }
        XCTAssertEqual(fits(3000, 2001), [3000, 2000])
        XCTAssertEqual(fits(800, 600), [1600, 1200])
        XCTAssertEqual(fits(6000, 3000), [5120, 2560])
        XCTAssertEqual(fits(900, 2000), [1280, 2844])
        XCTAssertNil(fits(0, 600))
        for size in [(3000, 2001), (800, 600), (6000, 3000), (900, 2000), (500, 4000)] as [(CGFloat, CGFloat)] {
            XCTAssertTrue(AddedDisplay.valid([display.fitted(to: CGSize(width: size.0, height: size.1))!]), "\(size)")
        }
    }

    /// A workspace's window is found again by its ID, else by its app and title where only one has them, and never by a reused ID.
    func testAWorkspaceFindsItsWindows() throws {
        func info(_ id: UInt32, _ title: String, _ app: String = "app.one") -> WindowInfo {
            WindowInfo(id: id, title: title, appName: "One", bundleID: app, width: 800, height: 600)
        }
        let room = CGRect(x: 0, y: 0, width: 1000, height: 800), frame = CGRect(x: 100, y: 80, width: 500, height: 400)
        let entry = try XCTUnwrap(WorkspaceEntry(window: info(7, "Notes"), frame: frame, in: room, screen: 0, minimized: false))
        XCTAssertEqual(entry.match([info(7, "Notes"), info(8, "Notes")]), 7)
        XCTAssertEqual(entry.match([info(9, "Notes")]), 9)
        XCTAssertNil(entry.match([info(8, "Notes"), info(9, "Notes")]))
        XCTAssertNil(entry.match([info(7, "Notes", "app.two")]))
        XCTAssertEqual(entry.frame(in: CGRect(x: 0, y: 0, width: 2000, height: 1600)), CGRect(x: 200, y: 160, width: 1000, height: 800))
        let place = try XCTUnwrap(DisplayPlacement(frame: frame, in: room, screen: 0))
        let workspace = Workspace(entries: [entry], displays: [AddedDisplay(slot: 1, width: 3840, height: 2160)], fitted: [1], placements: [1: place], desktop: place)
        defer { UserDefaults.standard.removeObject(forKey: "SillClient.workspaces.Fixture") }
        Workspace.save(workspace, named: "Work", of: "Fixture")
        let kept = try XCTUnwrap(Workspace.all(of: "Fixture")["Work"])
        XCTAssertEqual(kept.displays, workspace.displays)
        XCTAssertEqual(kept.entries.first?.match([info(7, "Notes")]), 7)
        XCTAssertEqual(kept.desktop?.frame(in: room), frame)
        XCTAssertFalse(try XCTUnwrap(UserDefaults.standard.data(forKey: "SillClient.workspaces.Fixture")).range(of: Data("Notes".utf8)) != nil, "no title is stored")
        Workspace.save(nil, named: "Work", of: "Fixture")
        XCTAssertTrue(Workspace.all(of: "Fixture").isEmpty)
    }
}
