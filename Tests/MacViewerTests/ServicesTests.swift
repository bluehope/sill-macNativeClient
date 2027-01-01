import XCTest
import StreamProtocol
@testable import MacViewerKit
@testable import SillViewer

final class ServicesTests: XCTestCase {
    func testLockedDesktopOnly() {
        let shift = InputEvent.key(hidUsage: 225, down: true, modifiers: 0)
        XCTAssertTrue(ViewerSession.loginInput(shift, source: .desktop, paired: true, offConsole: nil))
        XCTAssertFalse(ViewerSession.loginInput(shift, source: .desktop, paired: nil, offConsole: nil))
        XCTAssertFalse(ViewerSession.loginInput(shift, source: .window(7), paired: true, offConsole: nil))
        XCTAssertFalse(ViewerSession.loginInput(shift, source: .desktop, paired: true, offConsole: true))
        XCTAssertFalse(ViewerSession.loginInput(.text(""), source: .desktop, paired: true, offConsole: false))
    }

    func testMenuVersionAndReplyToken() {
        var cursor = MenuCursor()
        let roots = [MacMenuItem(id: "1", title: "File", submenu: true)]
        XCTAssertTrue(cursor.accept(MacMenu(version: 2, menus: roots)))
        cursor.wait(for: 8)
        XCTAssertFalse(cursor.accept(MacMenu(version: 2, answering: 7, items: [])))
        XCTAssertEqual(cursor.entries, roots)
        XCTAssertTrue(cursor.accept(MacMenu(version: 3, answering: 8, items: roots)))
        XCTAssertNil(cursor.version)
        XCTAssertTrue(cursor.entries.isEmpty)
    }

    func testTextTransfer() {
        XCTAssertTrue(TextTransfer.accepts("한글"))
        XCTAssertFalse(TextTransfer.accepts(""))
        XCTAssertFalse(TextTransfer.accepts(String(repeating: "한", count: Clipboard.maxTextBytes / 3 + 1)))
        XCTAssertFalse(TextTransfer.accepts(String(repeating: "\u{01}", count: Clipboard.maxTextBytes)))
    }

    func testAudioLossAndDuplicates() {
        var seq = SoundSequence(epoch: 3)
        func packets(_ n: UInt32, _ epoch: Int = 3) -> AudioPackets {
            AudioPackets(epoch: epoch, seq: n, segmentStart: false, packets: [Data([1])])
        }
        XCTAssertNil(seq.accept(packets(0, 2)))
        XCTAssertEqual(seq.accept(packets(.max)), true)
        XCTAssertEqual(seq.accept(packets(0)), false)
        XCTAssertNil(seq.accept(packets(0)))
        XCTAssertEqual(seq.accept(packets(8)), true)
    }

    func testSafeDockFolders() {
        for name in ["..", "a/b", ".", "a-b", ""] {
            let slug = DockProxies.slug(name)
            XCTAssertTrue(slug.hasPrefix("app-"))
            XCTAssertFalse(slug.contains("/"))
            XCTAssertFalse(slug.contains("."))
        }
        XCTAssertNotEqual(DockProxies.slug("a/b"), DockProxies.slug("a-b"))
    }

    func testPresetIntegrityAndScreenRemoval() throws {
        let w = WindowInfo(id: 5, title: "Project Memo", appName: "Test", bundleID: "local.test", width: 300, height: 150)
        let entry = try XCTUnwrap(WorkspaceEntry(window: w, frame: CGRect(x: -500, y: 990, width: 700, height: 800),
                                                in: CGRect(x: 0, y: 0, width: 600, height: 800), screen: 2, minimized: false))
        let screen = CGRect(x: -320, y: 0, width: 320, height: 200)
        XCTAssertTrue(screen.contains(entry.frame(in: screen)))
        var a = w, b = w
        a.id = 2
        b.id = 3
        XCTAssertNil(entry.match([a, b]))
        XCTAssertEqual(entry.match([b]), b.id)
        b.id = w.id
        b.title = "Other"
        XCTAssertNil(entry.match([b]))
        let layout = Workspace(entries: [entry], preferences: ["display-1": true, "display-2": false])
        let data = try JSONEncoder().encode(layout)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(w.title))
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: data).preferences, layout.preferences)
    }
}

extension ServicesTests {
    func testPerDisplayFitBoundsAndPolicy() throws {
        let original = MacSurface(slot: 2, width: 3840, height: 2160, motion: true)
        for (w, h, width, height) in [(480,270,1920,1080), (2560,1664,2560,1664),
                                       (1520,920,1784,1080), (1600,1080,1600,1080),
                                       (1480,1480,1600,1600), (1440,1536,1500,1600),
                                       (2402,1663,2404,1664), (7680,4320,5120,2880), (1440,3200,1296,2880)] {
            let updated = try XCTUnwrap(original.fitted(to: CGSize(width: w, height: h)))
            XCTAssertEqual(updated, MacSurface(slot: 2, width: width, height: height, motion: true))
            XCTAssertTrue(MacSurface.valid([updated]))
        }
        XCTAssertNil(original.fitted(to: .zero))
        XCTAssertNil(original.fitted(to: CGSize(width: CGFloat.infinity, height: 1)))
        XCTAssertNil(MacSurface(window: 4, width: 0, height: 0).fitted(to: CGSize(width: 1600, height: 900)))
    }

    func testSideFitKeepsRetinaFloorAndIsStable() throws {
        let slot = MacSurface(slot: 1, width: 3840, height: 2160)
        for w in [1, 480, 760, 1280, 1520, 1599, 1600, 1920, 3840, 5120, 7680] {
            for h in [1, 270, 460, 920, 1079, 1080, 1440, 1599, 1600, 2160, 2880, 3200] {
                let fit = try XCTUnwrap(slot.fitted(to: CGSize(width: w, height: h)))
                XCTAssertTrue(MacSurface.valid([fit]))
                XCTAssertGreaterThanOrEqual(min(fit.width, fit.height), 1080)
                XCTAssertGreaterThanOrEqual(max(fit.width, fit.height), 1600)
                XCTAssertEqual(fit.fitted(to: CGSize(width: fit.width, height: fit.height)), fit)
            }
        }
    }

    func testDualWorkspaceMigration() throws {
        let old = Data(#"{"entries":[],"preferences":{}}"#.utf8)
        var layout = try JSONDecoder().decode(Workspace.self, from: old)
        XCTAssertNil(layout.fittedDisplays)
        let base = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let place = try XCTUnwrap(DisplayPlacement(frame: CGRect(x: -960, y: 0, width: 960, height: 540), in: base, screen: 1))
        layout.placements = [2: place]
        layout.displays = [MacSurface(slot: 1, width: 5120, height: 2880),
                           MacSurface(slot: 2, width: 3840, height: 2160, motion: true)]
        layout.fittedDisplays = [2]
        let saved = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(saved.displays, layout.displays)
        XCTAssertEqual(saved.fittedDisplays, [2])
        XCTAssertEqual(saved.placements?[2]?.frame(in: CGRect(x: 0, y: 0, width: 1440, height: 900)),
                       CGRect(x: 720, y: 0, width: 720, height: 450))
    }
}
