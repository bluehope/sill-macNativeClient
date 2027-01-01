import AVFoundation
import AppKit
@testable import SillViewer
import StreamProtocol
import XCTest
@testable import MacViewerKit

/// A synthetic, loopback-only subprocess has no access to real input. Keep its
/// ephemeral code in memory and report only counts. No real session is locked.
final class LockedSessionTests: XCTestCase {
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = ""
        func append(_ data: Data) {
            lock.withLock { buffer += String(decoding: data, as: UTF8.self) }
        }
        func pairing() -> (String, String)? {
            let copy = lock.withLock { buffer }
            guard let range = copy.range(of: #"on port [0-9]+ .*Pair with [0-9 ]+ or "#, options: .regularExpression) else { return nil }
            let line = copy[range]
            guard let port = line.split(separator: " ").dropFirst(2).first,
                  let code = line.components(separatedBy: "Pair with ").last?.components(separatedBy: " or ").first else { return nil }
            return (String(port), code)
        }
        // Only the loopback fixture's in-memory output is parsed. Keep partial
        // lines until the subprocess sends the newline. Never print key values.
        var events: [Edge] {
            lock.withLock {
                buffer.components(separatedBy: "\n").dropLast().compactMap { line in
                    guard line.hasPrefix("Test input: key ") else { return nil }
                    let parts = line.split(separator: " ")
                    guard parts.count >= 5, ["down", "up", "repeat", "flags"].contains(parts[4]), let code = UInt16(parts[3]) else { return nil }
                    guard let i = line.firstIndex(of: "("), let j = line.lastIndex(of: ")"), i < j else { return nil }
                    return Edge(code: code, action: String(parts[4]), flags: String(line[line.index(after: i)..<j]))
                }
            }
        }

        var edges: [Bool] {
            lock.withLock {
                buffer.split(separator: "\n").compactMap { line in
                    if line.hasPrefix("Test input: key 49 down (") { return true }
                    if line.hasPrefix("Test input: key 49 up (") { return false }
                    return nil
                }
            }
        }
    }

    @MainActor
    private func waitUntil(_ label: String, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard condition() else {
            XCTFail("Timed out at \(label)")
            throw CocoaError(.executableRuntimeMismatch)
        }
    }

    @MainActor
    private func withSession(desktop: PictureView? = nil, _ body: (ViewerSession, Output, (String) throws -> Void, () -> WindowList?) throws -> Void) throws {
        guard let host = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Use Scripts/Milestones/check.sh")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = dir.appendingPathComponent("lock")
        func simulate(_ level: String) throws { try level.write(to: state, atomically: true, encoding: .utf8) }
        try simulate("0")
        let hostProcess = Process(), out = Pipe(), result = Output()
        hostProcess.executableURL = URL(fileURLWithPath: host)
        hostProcess.arguments = ["--synthetic", "--remote", "--pairing", "--no-clipboard", "--no-files"]
        hostProcess.environment = [
            "PATH": "/usr/bin:/bin", "SILL_TEST_LOOPBACK": "1", "SILL_TEST_NO_ROUTER": "1",
            "SILL_TEST_NO_SCREEN": "1", "SILL_TEST_LOCK_IGNORE_MAC": "1", "SILL_TEST_SOFTWARE_ENCODER": "1",
            "SILL_TEST_DISPLAYS": "Fixture:480x300@1:60:0,0", "SILL_TEST_LOCKED_FILE": state.path,
            "SILL_TEST_INPUT_LOG": "1"
        ]
        hostProcess.standardOutput = out
        hostProcess.standardError = out
        out.fileHandleForReading.readabilityHandler = { handle in result.append(handle.availableData) }
        try hostProcess.run()
        defer {
            if hostProcess.isRunning { hostProcess.terminate(); hostProcess.waitUntilExit() }
            out.fileHandleForReading.readabilityHandler = nil
        }
        try waitUntil("pairing") { result.pairing() != nil }
        let (port, code) = try XCTUnwrap(result.pairing())
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: port))
        let layer = AVSampleBufferDisplayLayer()
        var list: WindowList?
        var paired = false
        let client = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: desktop?.desktopSink() ?? VideoSink(renderer: layer.sampleBufferRenderer)) { event in
            DispatchQueue.main.async {
                if case .ready(let next) = event { list = next }
                if case .settings(let state) = event { paired = state.sessionPaired == true }
            }
        }
        defer { client.stop(); withExtendedLifetime(layer) {} }
        client.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 640, height: 400), screen: nil, fps: 30))
        #if DEBUG
        client.testMedia(.pass)
        #endif
        client.start(code: code)
        try waitUntil("desktop") { paired && list?.active == .desktop }
        #if DEBUG
        try waitUntil("first desktop picture") { client.mediaCounters.frames > 0 }
        #endif
        try body(client, result, simulate, { list })
    }

    @MainActor
    func testPresentationBoundaries() throws {
        let view = PictureView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        try withSession(desktop: view) { _, _, simulate, state in
            for level in ["1", "2", "0"] {
                let old = view.video
                try simulate(level)
                try waitUntil("transition " + level) {
                    guard let list = state() else { return false }
                    return (list.offConsole == true ? "2" : (list.locked == true ? "1" : "0")) == level
                }
                XCTAssertNil(old.superlayer)
                XCTAssertFalse(view.video === old)
                XCTAssertTrue(view.video.superlayer === view.layer)
                XCTAssertEqual(view.video.frame, view.bounds)
            }
        }
    }

    @MainActor
    func testClearBothWindowMenusBeforeReopening() {
        let remote = RemoteWindows()
        let item = WindowInfo(id: 77, title: "Private document", appName: "Text", bundleID: "", width: 640, height: 400)
        var list = WindowList(macName: "Test", windows: [item], active: .desktop)
        let menus = [NSMenu(), NSMenu()]
        for offConsole in [false, true] {
            list.offConsole = false
            list.locked = false
            remote.update(list)
            for menu in menus {
                remote.menuNeedsUpdate(menu)
                XCTAssertTrue(menu.items.contains { $0.title.contains(item.title) })
            }
            list.offConsole = offConsole
            list.locked = !offConsole
            remote.update(list)
            for menu in menus {
                XCTAssertTrue(menu.items.isEmpty)
                remote.menuNeedsUpdate(menu)
                XCTAssertFalse(menu.items.contains { $0.title.contains(item.title) })
            }
        }
    }

    @MainActor
    func testLoginTimingUnmodifiedStream() throws {
        _ = NSApplication.shared
        try withSession { client, result, simulate, state in
            var reports = [(LoginObserver.Phase, LoginTiming)]()
            client.observeLogin { reports.append(($0, $1)) }
            try waitUntil("ready") { reports.count == 1 }
            XCTAssertEqual(reports.first?.0, .waiting)
            try simulate("1")
            try waitUntil("locked frame") { reports.last?.1.lockToSubmissionMS != nil }
            try simulate("0")
            try waitUntil("returned frame") { reports.last?.1.unlockToSubmissionMS != nil }
            XCTAssertEqual(reports.map { $0.0 }, [.waiting, .locked, .locked, .unlocked, .unlocked])
            let timing = try XCTUnwrap(reports.last?.1)
            let lockMS = try XCTUnwrap(timing.lockToSubmissionMS)
            let unlockMS = try XCTUnwrap(timing.unlockToSubmissionMS)
            let data = try JSONEncoder().encode(timing)
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Int])
            XCTAssertEqual(saved, ["lockToSubmissionMS":lockMS, "unlockToSubmissionMS":unlockMS])
            print("Login normal lockMS", lockMS, "unlockMS", unlockMS)
            client.observeLogin(nil)
            try simulate("1")
            try waitUntil("unobserved lock") { state()?.locked == true }
            XCTAssertEqual(reports.count, 5)
            XCTAssertTrue(result.events.isEmpty)
        }
    }

    @MainActor
    func testLoginTimingWithSyntheticDesktop() throws {
        _ = NSApplication.shared
        try withSession { client, result, simulate, state in
            let remote = RemoteWindows()
            remote.session = client
            defer { remote.session = nil }
            remote.update(try XCTUnwrap(state()))
            let menu = NSMenu()
            remote.menuNeedsUpdate(menu)
            XCTAssertNotNil(menu.item(withTitle: "로그인 반응 측정…"))
            remote.showLoginTiming()
            let panel = try XCTUnwrap(remote.loginPanel)
            panel.orderOut(nil)
            #if DEBUG
            client.testMedia(.silence)
            #endif
            try simulate("1")
            try waitUntil("locked notice") { panel.phase == .locked && state()?.locked == true }
            remote.update(try XCTUnwrap(state()))
            remote.menuNeedsUpdate(menu)
            XCTAssertNotNil(menu.item(withTitle: "로그인 반응 측정…"))
            XCTAssertNil(menu.item(withTitle: "연결 진단…"))
            XCTAssertTrue(remote.loginPanel === panel)
            XCTAssertNil(panel.report.lockToSubmissionMS)
            #if DEBUG
            client.testMedia(.pass)
            #endif
            try waitUntil("first locked keyframe") { panel.report.lockToSubmissionMS != nil }
            try simulate("0")
            try waitUntil("first unlocked keyframe") {
                panel.phase == .unlocked && panel.report.unlockToSubmissionMS != nil
            }
            print("Login withheld lockMS", panel.report.lockToSubmissionMS ?? -1,
                  "unlockMS", panel.report.unlockToSubmissionMS ?? -1)
            XCTAssertNil(panel.report.fieldVisibleMS)
            XCTAssertNil(panel.report.focusVisibleMS)
            XCTAssertNil(panel.report.firstResponseMS)
            try simulate("2")
            try waitUntil("off console invalidation") { remote.loginPanel == nil }
            XCTAssertEqual(panel.report, LoginTiming())
            XCTAssertTrue(result.events.isEmpty)
        }
    }

    @MainActor
    func testPairLockRapidInputAndOffConsole() throws {
        try withSession { client, result, simulate, state in
            #if DEBUG
            client.testMedia(.silence)
            #endif
            try simulate("1")
            try waitUntil("locked") { state()?.locked == true && state()?.offConsole != true && state()?.active == .desktop }
            let burst = (0..<40).map { $0.isMultiple(of: 2) }
            func sendBurst() { for down in burst { client.input(.key(hidUsage: 0x2c, down: down, modifiers: 0)) } }
            #if DEBUG
            let before = client.mediaCounters
            sendBurst()
            try waitUntil("locked video withheld") { client.mediaCounters.filtered > before.filtered }
            XCTAssertTrue(result.edges.isEmpty)
            client.testMedia(.pass)
            try waitUntil("new locked picture") { client.mediaCounters.frames > before.frames }
            XCTAssertTrue(result.edges.isEmpty)
            #endif
            sendBurst()
            try waitUntil("ordered locked input") { result.edges.count >= burst.count }
            XCTAssertEqual(result.edges, burst)
            try simulate("2")
            try waitUntil("off console") { state()?.offConsole == true }
            sendBurst()
            RunLoop.current.run(until: Date().addingTimeInterval(0.7))
            XCTAssertEqual(result.edges, burst)
            try simulate("0")
            try waitUntil("unlocked") { state()?.locked != true && state()?.active == .desktop }
            print("Synthetic locked session 40/40 ordered, off-console 0/40")
        }
    }

    private struct Edge: Equatable {
        let code: UInt16
        let action: String
        var flags = "none"
    }

    @MainActor
    private func event(_ code: UInt16, _ type: NSEvent.EventType,
                       flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                       context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: code))
    }

    // Real Viewer and Host transport, dry-run Host output, offscreen AppKit
    // editors. Deliberately no system-wide event posting or input-source changes.
    @MainActor
    func testInputCadenceAndEditors() throws {
        _ = NSApplication.shared
        try withSession { client, output, _, _ in
            let view = PictureView(frame: .zero)
            view.send = { client.input($0) }
            // Unique physical keys allow drops and duplicates to be counted
            // separately from reordered pairs. Translate only this test alphabet.
            let codes: [UInt16] = [18, 21, 27, 22, 25, 26, 23, 20, 19, 29, 28, 24]
            let symbols = Dictionary(uniqueKeysWithValues: zip(codes, "14-69753208=".map(String.init)))
            let expected = codes.map { symbols[$0]! }.joined()
            let pairs = codes.flatMap { [Edge(code: $0, action: "down"), Edge(code: $0, action: "up")] }
            for secure in [false, true] {
                for interval in [120, 40, 0] {
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 50),
                                          styleMask: [.titled], backing: .buffered, defer: false)
                    let rect = NSRect(x: 5, y: 5, width: 320, height: 32)
                    let field: NSTextField = secure ? NSSecureTextField(frame: rect) : NSTextField(frame: rect)
                    window.contentView?.addSubview(field)
                    field.selectText(nil)
                    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                    XCTAssertTrue((field.cell is NSSecureTextFieldCell) == secure)
                    defer { window.endEditing(for: nil); field.stringValue = "" }
                    let offset = output.events.count
                    for code in codes {
                        view.keyDown(with: try event(code, .keyDown))
                        view.keyUp(with: try event(code, .keyUp))
                        if interval > 0 {
                            RunLoop.current.run(until: Date().addingTimeInterval(Double(interval) / 1000))
                        }
                    }
                    let deadline = Date().addingTimeInterval(3)
                    while output.events.count < offset + pairs.count, Date() < deadline {
                        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                    let edges = Array(output.events.dropFirst(offset))
                    let downs = edges.filter { $0.action == "down" }.map(\.code)
                    var seen = Set<UInt16>()
                    let unique = downs.filter { seen.insert($0).inserted }
                    let missing = Set(codes).subtracting(seen).count
                    let duplicate = downs.count - unique.count
                    let order = zip(codes.filter(seen.contains), unique.filter(codes.contains)).filter { $0 != $1 }.count
                    for code in downs {
                        if let text = symbols[code] { editor.insertText(text, replacementRange: editor.selectedRange()) }
                    }
                    window.endEditing(for: nil)
                    let match = field.stringValue == expected
                    let kind = secure ? "secure" : "plain"
                    print("Input fixture field=\(kind) interval=\(interval) edges=\(edges.count) missing=\(missing) duplicate=\(duplicate) order=\(order) match=\(match)")
                    XCTAssertTrue(edges == pairs)
                    XCTAssertTrue(match)
                }
            }
        }
    }

    @MainActor
    func testModifierReleaseOnceAcrossFocusLoss() throws {
        _ = NSApplication.shared
        try withSession { client, output, _, _ in
            let view = PictureView(frame: .zero)
            view.send = { client.input($0) }
            let shift = try event(56, .flagsChanged, flags: .shift)
            let control = try event(59, .flagsChanged, flags: [.control, .shift])
            let down = try event(18, .keyDown, flags: [.control, .shift])
            let up = try event(18, .keyUp)
            let rounds = 8
            for _ in 0..<rounds {
                view.flagsChanged(with: shift)
                view.flagsChanged(with: control)
                view.keyDown(with: down)
                _ = view.resignFirstResponder()
                view.keyUp(with: up)
                view.releaseInput()
            }
            try waitUntil("focus edges") { output.events.count >= rounds * 6 }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let received = output.events
            let regular = received.filter { $0.code == 18 }
            let shifts = received.filter { $0.code == 56 }.count
            let controls = received.filter { $0.code == 59 }.count
            print("Focus fixture rounds=\(rounds) edges=\(received.count) shift=\(shifts) control=\(controls) ordinary=\(regular.count)")
            XCTAssertEqual(shifts, rounds * 2)
            XCTAssertEqual(controls, rounds * 2)
            XCTAssertEqual(received.count, rounds * 6)
            XCTAssertTrue(regular.map(\.action) == Array(repeating: ["down", "up"], count: rounds).flatMap { $0 })
            let both = "control + shift"
            let flags = ["shift", both, both, both, "shift", "none"]
            XCTAssertTrue(received.map(\.flags) == Array(repeating: flags, count: rounds).flatMap { $0 })
            XCTAssertTrue(received.map(\.code) == Array(repeating: [56, 59, 18, 18, 59, 56] as [UInt16], count: rounds).flatMap { $0 })
        }
    }
}
