#if DEBUG
import AppKit
import Network
import Security
import StreamProtocol
@testable import MacClient
import XCTest

/// Today's host and the Mac viewer's own session code on loopback. The host is synthetic: made-up displays, the software
/// encoder, no real screen, input or clipboard. The device key is made in memory, and the saved Macs are put back after.
final class HostTests: XCTestCase {
    private final class Host {
        let process = Process()
        private let log = Pipe(), lock = NSLock()
        private var said = ""
        var output: String { lock.lock(); defer { lock.unlock() }; return said }

        init(_ path: String, _ extra: [String], directory: URL, realWindows: Bool, environment: [String: String]) throws {
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["--synthetic", "--no-clipboard"] + (environment["SILL_TEST_FILES_PICK"] == nil ? ["--no-files"] : []) + extra
            process.environment = ["PATH": "/usr/bin:/bin", "SILL_TEST_LOOPBACK": "1", "SILL_TEST_SOFTWARE_ENCODER": "1",
                                   "SILL_TEST_NO_ROUTER": "1", "SILL_TEST_NO_SCREEN": "1", "SILL_TEST_LOCK_IGNORE_MAC": "1",
                                   "SILL_TEST_INPUT_LOG": "1", "SILL_TEST_REMOTE_DIR": directory.path,
                                   "SILL_TEST_DISPLAYS": "Left:480x300@1:60:0,0;Right:480x300@1:60:480,0"]
            if realWindows {
                process.environment?["SILL_TEST_NO_SCREEN"] = nil
                process.environment?["SILL_TEST_LOCKED_FILE"] = directory.appendingPathComponent("locked").path
            }
            process.environment?.merge(environment) { $1 }
            process.standardOutput = log
            process.standardError = log
            log.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let text = String(decoding: handle.availableData, as: UTF8.self)
                guard let self else { return }
                self.lock.lock(); self.said += text; self.lock.unlock()
            }
            try process.run()
        }

        func stop() {
            process.terminate()
            process.waitUntilExit()
            log.fileHandleForReading.readabilityHandler = nil
        }

        /// The plain door takes any free port and only advertises it, so ask macOS.
        func port() throws -> UInt16 {
            let lsof = Process(), out = Pipe()
            lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            lsof.arguments = ["-nP", "-a", "-p", String(process.processIdentifier), "-iTCP", "-sTCP:LISTEN", "-Fn"]
            lsof.standardOutput = out
            try lsof.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            lsof.waitUntilExit()
            return try XCTUnwrap(text.split(separator: "\n").compactMap { $0.split(separator: ":").last.flatMap { UInt16($0) } }.first)
        }
    }

    private var host: Host?
    private var directory = FileManager.default.temporaryDirectory
    private var savedMacs: Any?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        savedMacs = UserDefaults.standard.object(forKey: "SillClient.savedMacs")
        UserDefaults.standard.removeObject(forKey: "SillClient.savedMacs")
        let made = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256] as CFDictionary, nil)
        DeviceIdentity.useForTest(RemoteIdentity(privateKey: try XCTUnwrap(made)))
    }

    override func tearDown() {
        host?.stop()
        DeviceIdentity.useForTest(nil)
        UserDefaults.standard.set(savedMacs, forKey: "SillClient.savedMacs")
        try? FileManager.default.removeItem(at: directory)
    }

    private func start(_ extra: [String] = [], realWindows: Bool = false, environment: [String: String] = [:]) throws -> Host {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else { throw XCTSkip("Set SILL_VIEWER_TEST_HOST") }
        let host = try Host(path, extra, directory: directory, realWindows: realWindows, environment: environment)
        self.host = host
        wait("the host runs") { host.output.contains("Nothing is streaming yet") }
        return host
    }

    private func wait(_ what: String, _ seconds: TimeInterval = 15, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(done(), what)
    }

    /// Shows the Desktop, waits for pictures, presses the space bar and a mouse's five buttons.
    private func use(_ client: StreamClient, _ host: Host) {
        let lock = NSLock()
        var frames = 0, keys = 0
        client.onFrame = { _, key in lock.lock(); frames += 1; if key { keys += 1 }; lock.unlock() }
        wait("connected") { client.connected }
        wait("a window list") { !client.macName.isEmpty }
        client.select(.desktop)
        wait("the Desktop") { client.active == .desktop }
        wait("pictures") { lock.lock(); defer { lock.unlock() }; return keys > 0 && frames > 10 }
        // The Desktop's stops, each with the ID this Mac shows it by, and which one the Desktop is.
        XCTAssertEqual(client.hostDisplays.count, 2)
        XCTAssertEqual(client.desktopDisplay, client.hostDisplays.first?.id)
        client.sendInput(.key(hidUsage: 0x2c, down: true, modifiers: 0))
        client.sendInput(.key(hidUsage: 0x2c, down: false, modifiers: 0))
        wait("the key") { host.output.contains("key 49 down") && host.output.contains("key 49 up") }
        XCTAssertTrue(client.hostMiddleButton && client.hostSideButtons)
        for button in AuxiliaryMouseButton.allCases {
            client.sendInput(.pointer(button.down, x: 0.5, y: 0.5))
            client.sendInput(.pointer(button.up, x: 0.5, y: 0.5))
        }
        XCTAssertTrue(client.hostInputSource)
        client.sendInput(.inputSource(language: nil))
        wait("the input source") { host.output.contains("nput source") }
        wait("the middle and side buttons") { host.output.components(separatedBy: "auxiliary mouse up").count == 4 }
        print("viewer test: \(frames) frames")
    }

    /// The host stops answering with its connection open, as when a network goes away. The windows wait for it.
    @MainActor
    func testASilentHost() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = try start()
        let client = StreamClient()
        client.picksDesktopItself = false
        let windows = StreamWindows(client: client)
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { windows.closeAll(); client.disconnect() }
        wait("connected") { client.connected }
        windows.open(.desktop, focus: false)
        client.select(.desktop)
        wait("the Desktop") { client.active == .desktop }

        let shown = windows.local(.desktop)   // the window of the display it shows
        wait("its display's window") { windows.openSources.contains(shown) }
        let open = windows.openSources
        kill(host.process.processIdentifier, SIGSTOP)
        wait("the silence noticed") { client.reconnecting && !client.connected }
        windows.hold()
        XCTAssertEqual(windows.openSources, open)
        kill(host.process.processIdentifier, SIGCONT)
        wait("connected again", 30) { client.connected && !client.reconnecting }
        XCTAssertEqual(windows.openSources, open)
        windows.resume()
        wait("the Desktop again") { client.active == .desktop }
    }

    /// A session starts with the Virtual Desktop in a window of its own, at the window's size, with the controls over it.
    @MainActor
    func testASessionStartsWithTheDesktopAtItsWindowsSize() throws {
        guard ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_WINDOWS"] == "1" else { throw XCTSkip("Set SILL_VIEWER_TEST_WINDOWS=1: it opens a window") }
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = try start(["--virtual-desktop"], environment: ["SILL_TEST_VIRTUAL_DESKTOP": "1"])
        let client = StreamClient()
        client.picksDesktopItself = false
        let windows = StreamWindows(client: client)
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { windows.closeAll(); client.disconnect() }
        wait("connected") { client.connected }
        windows.openDesktop()
        let source = StreamSource.window(DesktopWindow.id(display: DisplayInfo.virtualDesktop))
        wait("the Virtual Desktop", 6) { client.showsVirtualDesktop }
        XCTAssertEqual(windows.openSources, [source])
        let window = try XCTUnwrap(NSApp.windows.compactMap { $0 as? StreamWindow }.first { $0.source == source && $0.isVisible })
        let size = window.container.bounds.size
        wait("its size") { abs(client.videoSize.width - size.width) <= 2 && abs(client.videoSize.height - size.height) <= 2 }
        XCTAssertTrue(window.container.subviews.last is ControlBar)
    }

    /// The Virtual Desktop has the size of the window here, and follows it. The host only says that it makes the display.
    @MainActor
    func testTheVirtualDesktopFollowsTheWindow() throws {
        let host = try start(["--virtual-desktop"], environment: ["SILL_TEST_VIRTUAL_DESKTOP": "1"])
        let client = StreamClient()
        client.picksDesktopItself = false
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { client.disconnect() }
        wait("connected") { client.connected }
        XCTAssertTrue(client.hostVirtualDesktop)
        XCTAssertEqual(client.hostDesktopStops, 3)
        let screen = ViewportScreen(pixelWidth: 2880, pixelHeight: 5120, scale: 2, phone: false, hz: 60)
        client.sendViewport(Viewport(width: 1600, height: 1000, scale: nil, fps: 60, screen: screen))
        client.select(.desktop)
        // The test's software encoder streams a pixel a point. The display is at two, which the host says.
        wait("a start on the Virtual Desktop") { client.showsVirtualDesktop && client.videoSize == CGSize(width: 1600, height: 1000) }
        client.sendViewport(Viewport(width: 2560, height: 1440, scale: nil, fps: 60, screen: screen))
        wait("5K") { client.videoSize == CGSize(width: 2560, height: 1440) }
        XCTAssertFalse(host.output.contains("beyond the backing"), "the display follows the window, it is not made again")
        client.pickDisplay(client.hostDisplays[1].id)
        wait("the second display") { client.desktopDisplay == client.hostDisplays[1].id }
        client.pickDisplay(DisplayInfo.virtualDesktop)
        wait("the Virtual Desktop by its ID") { client.showsVirtualDesktop && client.desktopDisplay == DisplayInfo.virtualDesktop }
        client.showNextDisplay()
        wait("the first display") { client.active == .desktop && !client.showsVirtualDesktop }
        client.showVirtualDesktop()
        wait("the Virtual Desktop by its name") { client.showsVirtualDesktop }
        print("viewer test: the virtual desktop", host.output.components(separatedBy: "\n").filter { $0.contains("irtual") }.joined(separator: " | "))
    }

    /// 5K whatever the window, its own size again, and the captures started again on the other Mac.
    @MainActor
    func testAFixedDesktopSizeAndRefreshPicture() throws {
        guard ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_WINDOWS"] == "1" else { throw XCTSkip("Set SILL_VIEWER_TEST_WINDOWS=1: it opens a window") }
        NSApplication.shared.setActivationPolicy(.accessory)
        let saved = UserDefaults.standard.object(forKey: "SillClient.desktopSize")
        defer { UserDefaults.standard.set(saved, forKey: "SillClient.desktopSize") }
        DesktopSize.current = .fiveK
        let host = try start(["--virtual-desktop"], environment: ["SILL_TEST_VIRTUAL_DESKTOP": "1"])
        let client = StreamClient()
        client.picksDesktopItself = false
        let windows = StreamWindows(client: client)
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { windows.closeAll(); client.disconnect() }
        wait("connected") { client.connected }
        XCTAssertNil(client.lockNotice)
        windows.openDesktop()
        wait("5K") { client.showsVirtualDesktop && client.videoSize == CGSize(width: 2560, height: 1440) }
        windows.chooseDesktopSize(.uhd)
        wait("4K") { client.videoSize == CGSize(width: 1920, height: 1080) }
        windows.chooseDesktopSize(.fit)
        let window = try XCTUnwrap(NSApp.windows.compactMap { $0 as? StreamWindow }.first { $0.isVisible })
        let size = window.container.bounds.size
        wait("its window's") { abs(client.videoSize.width - size.width) <= 2 && abs(client.videoSize.height - size.height) <= 2 }
        XCTAssertTrue(client.hostRebuildDesk)
        let starts = { host.output.components(separatedBy: "Streaming a synthetic").count }
        let before = starts()
        client.refreshPicture()
        wait("the capture again") { starts() == before + 1 }
    }

    /// Frames before pixels: a link that is behind makes the Desktop's picture smaller, never its display, and only for a device
    /// that asks.
    @MainActor
    func testTheDesktopShrinksForADeviceThatPutsFramesFirst() throws {
        let host = try start(["--virtual-desktop"], environment: ["SILL_TEST_VIRTUAL_DESKTOP": "1"])
        let client = StreamClient()
        client.picksDesktopItself = false
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { client.disconnect() }
        wait("connected") { client.connected }
        XCTAssertTrue(client.hostStreamPriority)
        var viewport = Viewport(width: 2560, height: 1440, scale: nil, fps: 60,
                                screen: ViewportScreen(pixelWidth: 2880, pixelHeight: 5120, scale: 2, phone: false, hz: 60))
        func say(_ motion: Bool, _ level: Int) {
            (viewport.preferMotion, viewport.congestionLevel) = (motion, level)
            client.send(.viewport, payload: Wire.encode(viewport))
        }
        say(false, 2)
        client.select(.desktop)
        wait("the whole picture") { client.showsVirtualDesktop && client.videoSize == CGSize(width: 2560, height: 1440) }
        say(true, 2)
        wait("a smaller one") { client.videoSize == CGSize(width: 1280, height: 720) }
        say(true, 0)
        wait("the whole again") { client.videoSize == CGSize(width: 2560, height: 1440) }
        XCTAssertEqual(host.output.components(separatedBy: "said, never made").count, 2, "the display was made once and kept")
    }

    /// A Mac with no screen: Sill's display is its only one, and follows the window here too.
    @MainActor
    func testTheOnlyDisplayFollowsTheWindow() throws {
        let displays = directory.appendingPathComponent("displays.txt")
        try "standin".write(to: displays, atomically: true, encoding: .utf8)
        let host = try start(["--virtual-desktop"], environment: ["SILL_TEST_HEADLESS": displays.path, "SILL_TEST_DISPLAYS": ""])
        let client = StreamClient()
        client.picksDesktopItself = false
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { client.disconnect() }
        wait("connected") { client.connected }
        // On a 4K screen first, then larger on the 5K one beside it.
        var screen = ViewportScreen(pixelWidth: 2160, pixelHeight: 3840, scale: 2, phone: false, hz: 60)
        client.sendViewport(Viewport(width: 1600, height: 1000, scale: nil, fps: 60, screen: screen))
        client.select(.desktop)
        wait("its display") { host.output.contains("created 1600×1000 pt @2×") }
        screen = ViewportScreen(pixelWidth: 2880, pixelHeight: 5120, scale: 2, phone: false, hz: 60)
        client.sendViewport(Viewport(width: 2560, height: 1440, scale: nil, fps: 60, screen: screen))
        wait("5K in place") { host.output.contains("followed in place") }
        print("viewer test: the only display", host.output.components(separatedBy: "\n").filter { $0.contains("isplay") || $0.contains("irtual") }.joined(separator: " | "))
    }

    /// The stream comes in the color asked for, from this Mac's hardware encoder, and changes with it.
    @MainActor
    func testTheColorAskedFor() throws {
        guard ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_COLOR"] == "1" else { throw XCTSkip("Set SILL_VIEWER_TEST_COLOR=1 on a Mac with a 4:4:4 encoder") }
        let saved = UserDefaults.standard.object(forKey: "SillClient.videoColor")
        defer { UserDefaults.standard.set(saved, forKey: "SillClient.videoColor") }
        UserDefaults.standard.removeObject(forKey: "SillClient.videoColor")
        let host = try start(environment: ["SILL_TEST_SOFTWARE_ENCODER": "0"])
        let client = StreamClient()
        client.picksDesktopItself = false
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { client.disconnect() }
        wait("connected") { client.connected }
        client.sendViewport(Viewport(width: 480, height: 300, scale: nil, fps: 60))
        client.select(.desktop)
        for color in [VideoColor.c444, .c420, .c444Ten, .c422] {
            client.ask(for: color)
            wait(color.label) { client.videoColor == color }
        }
    }

    /// Two small windows of this test's own, streamed beside the Desktop. It reads the real screen, so it asks first.
    @MainActor
    func testWindowsBesideThePickedOne() throws {
        guard ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_WINDOWS"] == "1", CGPreflightScreenCaptureAccess() else {
            throw XCTSkip("Set SILL_VIEWER_TEST_WINDOWS=1 and allow Screen Recording")
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let windows = (0..<2).map { i -> NSWindow in
            let window = NSWindow(contentRect: NSRect(x: 40 + 260 * i, y: 40, width: 240, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "Side stream test \(i)"
            window.orderFrontRegardless()
            return window
        }
        defer { windows.forEach { $0.close() } }
        var step = 0
        func repaint() {
            step += 1
            for window in windows { window.backgroundColor = NSColor(hue: CGFloat(step % 20) / 20, saturation: 1, brightness: 1, alpha: 1) }
        }
        let ids = windows.map { UInt32($0.windowNumber) }

        let host = try start(realWindows: true)
        let client = StreamClient()
        let lock = NSLock()
        var got: [UInt32: [Bool]] = [:], sets: [UInt32: ParameterSets] = [:]
        client.onSideFrame = { id, _, key in lock.withLock { got[id, default: []].append(key) } }
        client.onSideParameterSets = { id, new in lock.withLock { sets[id] = new } }
        func count(_ id: UInt32) -> Int { lock.withLock { got[id]?.count ?? 0 } }
        func clear() { lock.withLock { got = [:] } }

        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { client.disconnect() }
        wait("the test's windows listed") { Set(ids).isSubset(of: client.windows.map(\.id)) }
        XCTAssertEqual(client.hostSideStreams, 6)
        client.requestSideStreams(ids)
        wait("both windows live") { repaint(); return ids.allSatisfy { count($0) > 10 } }
        XCTAssertTrue(ids.allSatisfy { id in lock.withLock { got[id]?.first == true } }, "each starts with a keyframe")

        let before = lock.withLock { sets[ids[0]]?.encoded() }
        windows[0].setContentSize(NSSize(width: 300, height: 200))
        wait("a resized window's new size") {
            repaint()
            let now = lock.withLock { sets[ids[0]]?.encoded() }
            return now != before
        }

        client.requestSideStreams([ids[1]])
        wait("one window only") { clear(); RunLoop.main.run(until: Date().addingTimeInterval(0.5)); repaint(); return count(ids[0]) == 0 }
        wait("the other still live") { repaint(); return count(ids[1]) > 5 }

        // The window picked is the main stream, so it is no longer one beside it. The other takes its place.
        client.select(.window(ids[1]))
        wait("the picked window") { client.active == .window(ids[1]) }
        client.requestSideStreams(ids)
        wait("the two changed places") { repaint(); return count(ids[0]) > 5 }
        clear()
        for _ in 0..<10 { repaint(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertEqual(count(ids[1]), 0, "the picked window is not also beside itself")
        windows[1].setContentSize(NSSize(width: 320, height: 220))
        wait("the picked window's new size", 1.5) { client.windows.first { $0.id == ids[1] }.map { $0.width == 320 } == true && client.videoSize.width == 320 }
        client.select(.desktop)
        wait("both beside the Desktop again") { repaint(); return count(ids[1]) > 5 }

        try Data("1".utf8).write(to: directory.appendingPathComponent("locked"))
        wait("the lock said") { client.hostSideStreams == 0 && client.windows.isEmpty }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        clear()
        for _ in 0..<10 { repaint(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertEqual(count(ids[1]), 0, "no window's picture while locked")
        try Data("0".utf8).write(to: directory.appendingPathComponent("locked"))
        wait("live again after the unlock") { repaint(); return count(ids[1]) > 5 }
    }

    @MainActor
    func testThePlainDoor() throws {
        let host = try start()
        let client = StreamClient()
        defer { client.disconnect() }
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        use(client, host)
    }
    /// A workspace through the menu's own item: a window closed here comes back in its place. Another process's small window on
    /// the real screen, so it asks first.
    @MainActor
    func testTheMenuOpensAWorkspace() throws {
        guard ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_WINDOWS"] == "1", CGPreflightScreenCaptureAccess() else {
            throw XCTSkip("Set SILL_VIEWER_TEST_WINDOWS=1 and allow Screen Recording")
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        // An app of its own, as a window without a bundle ID is never kept.
        let other = directory.appendingPathComponent("Other.app").path
        let script = """
            ObjC.import('AppKit'); var w;
            function run() {
                w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(40, 40, 320, 200), 1, 2, false);
                w.title = 'Workspace test'; w.orderFrontRegardless;
            }
            """
        for command in [["/usr/bin/osacompile", "-s", "-l", "JavaScript", "-o", other, "-e", script],
                        ["/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", "app.getsill.test.other", other + "/Contents/Info.plist"],
                        ["/usr/bin/codesign", "-f", "-s", "-", other], ["/usr/bin/open", "-n", "-g", other]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, command[0])
        }
        defer { NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "app.getsill.test.other" }.forEach { $0.terminate() } }

        let host = try start(["--virtual-desktop"], realWindows: true, environment: ["SILL_TEST_VIRTUAL_DESKTOP": "1"])
        let app = AppDelegate()
        let client = app.client, windows = app.windows
        client.picksDesktopItself = false
        let status = StatusMenu(app: app)
        func item(_ title: String, in menu: NSMenu) -> NSMenuItem? {
            menu.items.lazy.compactMap { $0.title == title ? $0 : $0.submenu.flatMap { item(title, in: $0) } }.first
        }
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        defer { windows.closeAll(); client.disconnect() }
        wait("the other app's window listed") { client.windows.contains { $0.title == "Workspace test" } }
        defer { Workspace.save(nil, named: "Work", of: client.macName) }
        let source = StreamSource.window(try XCTUnwrap(client.windows.first { $0.title == "Workspace test" }).id)
        windows.openDesktop()
        wait("the Virtual Desktop") { client.showsVirtualDesktop }
        windows.open(source)
        windows.flipTest(to: source)
        wait("its stream") { client.active == source }
        windows.window(of: source)?.setFrameOrigin(NSPoint(x: 420, y: 300))
        let frame = windows.window(of: source)?.frame
        // The name is asked on that window alone: the app goes on meanwhile.
        windows.saveWorkspace()
        let asked = try XCTUnwrap(windows.window(of: source)?.attachedSheet)
        XCTAssertNil(NSApp.modalWindow)
        (asked.initialFirstResponder as? NSTextField)?.stringValue = "Work"
        windows.window(of: source)?.endSheet(asked, returnCode: .alertFirstButtonReturn)
        wait("the name kept") { Workspace.all(of: client.macName)["Work"] != nil }
        windows.window(of: source)?.close()
        XCTAssertNil(windows.window(of: source))

        let menu = NSMenu()
        status.menuNeedsUpdate(menu)
        let work = try XCTUnwrap(item("Work", in: menu))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(work.action), to: work.target, from: work))
        wait("its window back") { windows.window(of: source) != nil }
        RunLoop.main.run(until: Date().addingTimeInterval(4))
        XCTAssertEqual(windows.window(of: source)?.frame, frame, "in its place")
        XCTAssertEqual(windows.openSources.count, 2, "and the Desktop, once")
    }

    /// Get Files: what is picked on the other Mac arrives whole.
    func testFilesPickedOnTheOtherMac() throws {
        let file = directory.appendingPathComponent("Report.txt"), into = directory.appendingPathComponent("into")
        let bytes = Data((0..<400_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: file)
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: false)
        let host = try start(["--pairing", "--remote"], environment: ["SILL_TEST_FILES_PICK": file.path, "SILL_TEST_FILES_LOG": "1"])
        let (port, digits) = try code(of: host)
        let client = StreamClient()
        defer { client.disconnect() }
        client.pairTyped(code: digits, address: "127.0.0.1:\(port)")
        wait("files offered") { client.hostGivesFiles }
        RunLoop.main.run(until: Date().addingTimeInterval(1))   // the list comes a moment before the host's file rules
        client.getFiles(into: into)
        wait("the file") { client.fileNote == "Received 1 file." }
        XCTAssertEqual(try? Data(contentsOf: into.appendingPathComponent("Report.txt")), bytes, client.fileNote ?? "")
    }

    private static func local(_ port: UInt16) -> NWEndpoint { .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }

    /// The remote door's port and the code the host prints.
    private func code(of host: Host) throws -> (port: String, digits: String) {
        let pattern = try NSRegularExpression(pattern: #"on port (\d+) .*Pair with ([0-9 ]+) or "#)
        func match() -> NSTextCheckingResult? {
            let text = host.output
            return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        }
        wait("a code") { match() != nil }
        let text = host.output as NSString, found = try XCTUnwrap(match())
        return (text.substring(with: found.range(at: 1)), text.substring(with: found.range(at: 2)).filter(\.isNumber))
    }

    /// The typed code over TLS, the session it opens, the same Mac again after its host restarted, and another Mac at its address.
    @MainActor
    func testPairingReconnectingAndAnotherMac() throws {
        let host = try start(["--pairing", "--remote"])
        let (port, digits) = try code(of: host)
        let client = StreamClient()
        defer { client.disconnect() }
        client.pairTyped(code: digits, address: "127.0.0.1:\(port)")
        wait("paired") { client.savedMacs.count == 1 }
        use(client, host)
        let id = try XCTUnwrap(client.savedMacs.first?.macID)
        XCTAssertEqual(client.session?.macID, id)

        host.stop()
        wait("the loss") { !client.connected }
        XCTAssertTrue(client.windows.isEmpty && client.active == .none)
        let again = try start(["--pairing", "--remote=\(port)"])
        wait("connected again by itself", 25) { client.connected }
        use(client, again)

        // The same address with another key: refused, and not tried again.
        client.disconnect()
        client.savedMacs[0].pin = Data(repeating: 7, count: 32)
        client.connectRemotely(id)
        wait("the other Mac is refused") { client.status.hasPrefix("Another Mac answered") }
        XCTAssertFalse(client.connected)
    }

    /// Sill quit in an orderly way, which says goodbye, and started again: as a connection that was lost.
    func testAHostThatStartsAgainIsFoundAgain() throws {
        let host = try start(["--pairing", "--remote", "--virtual-display"])
        let (port, digits) = try code(of: host)
        let client = StreamClient()
        defer { client.disconnect() }
        client.pairTyped(code: digits, address: "127.0.0.1:\(port)")
        wait("connected") { client.connected }
        host.stop()
        wait("the goodbye") { !client.connected }
        XCTAssertTrue(client.reconnecting, client.status)
        let again = try start(["--pairing", "--remote=\(port)", "--virtual-display"])
        wait("connected again by itself", 25) { client.connected }
        XCTAssertFalse(client.reconnecting)
        XCTAssertTrue(again.output.contains("connected"))
    }

    func testAMistypedCodeStaysHere() {
        let client = StreamClient()
        client.pairTyped(code: "123", address: "127.0.0.1:1")
        guard case .failed = client.pairing else { return XCTFail("a short code was sent") }
        XCTAssertNil(client.pairingLink)
    }
}
#endif
