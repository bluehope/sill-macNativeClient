import AppKit
import MacViewerKit
import StreamProtocol
@testable import SillViewer
import XCTest

final class WindowTests: XCTestCase {
    @MainActor
    func testColorStatusFollowsSourceAndLock() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        defer { remote.clear() }
        let menu = NSMenu()
        var list = WindowList(macName: "Test", windows: [], active: .desktop)
        list.macVideoLab = 1
        remote.update(list)
        func status() -> NSMenuItem? {
            remote.menuNeedsUpdate(menu)
            return menu.items.first { $0.title.hasPrefix("HEVC 수신") }
        }
        XCTAssertNil(status())
        remote.received = .c420
        XCTAssertEqual(status()?.isEnabled, false)
        XCTAssertTrue(try XCTUnwrap(status()).title.contains("요청 4:4:4"))
        let stale = try XCTUnwrap(menu.item(withTitle: "HEVC 색상")?.submenu?.items.first)
        remote.received = .c444
        XCTAssertNil(status())
        remote.received = .c420
        list.active = .window(17)
        remote.update(list)
        XCTAssertNil(status())
        remote.received = .c422
        XCTAssertTrue(try XCTUnwrap(status()).title.contains("4:2:2"))
        list.locked = true
        remote.update(list)
        XCTAssertNil(status())
        _ = NSApp.sendAction(try XCTUnwrap(stale.action), to: remote, from: stale)
        list.locked = false
        remote.update(list)
        XCTAssertNil(status())
        XCTAssertEqual(menu.item(withTitle: "HEVC 색상")?.submenu?.item(withTitle: StudioColor.c444.label)?.state, .on)
    }

    @MainActor
    func testGestureAxesAndSystemChords() throws {
        _ = NSApplication.shared
        for (x, y, name) in [(1, 0, "swipeRight"), (-1, 0, "swipeLeft"),
                              (0, 1, "swipeDown"), (0, -1, "swipeUp"),
                              (1, 1, "swipeDown"), (-2, 1, "swipeLeft")] {
            XCTAssertEqual(PictureView.swipeName(x: CGFloat(x), y: CGFloat(y)), name)
        }
        XCTAssertNil(PictureView.swipeName(x: 0, y: 0))
        XCTAssertNil(PictureView.swipeName(x: .nan, y: 1))
        func isSystem(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            return PictureView.systemChord(event)
        }
        for code: UInt16 in [48, 49, 50] {
            XCTAssertTrue(try isSystem(code, .command))
            XCTAssertFalse(try isSystem(code, .control))
        }
        for code: UInt16 in [20, 21, 23] {
            XCTAssertFalse(try isSystem(code, .command))
            XCTAssertTrue(try isSystem(code, [.shift, .command]))
        }
        for code: UInt16 in [123, 124, 125, 126] {
            XCTAssertTrue(try isSystem(code, .control))
            XCTAssertFalse(try isSystem(code, .command))
        }
        let view = PictureView(frame: .zero)
        view.send = { _ in XCTFail("unfocused key") }
        view.shortcutTarget = { true }
        view.remoteSwipe = { _ in XCTFail("unfocused swipe"); return true }
        view.frameSize = CGSize(width: 5120, height: 2880)
        XCTAssertFalse(view.forwardSwipe(x: 1, y: 0))
    }

    @MainActor
    func testShortcutReleasesOnceOnFocusLoss() throws {
        _ = NSApplication.shared
        let view = PictureView(frame: .zero)
        var keys = [UInt16]()
        var down = [Bool]()
        view.send = { event in
            if case .key(let key, let pressed, _) = event { keys.append(key); down.append(pressed) }
        }
        func event(_ type: NSEvent.EventType, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.command],
                                           timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                           charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        XCTAssertFalse(view.takeSystemChord(try event(.keyDown, 48)))
        view.frameSize = CGSize(width: 5120, height: 2880)
        XCTAssertFalse(view.takeSystemChord(try event(.keyDown, 0)))
        XCTAssertTrue(view.takeSystemChord(try event(.keyDown, 48)))
        _ = view.resignFirstResponder()
        XCTAssertFalse(view.takeSystemChord(try event(.keyUp, 48)))
        view.releaseInput()
        XCTAssertEqual(keys, [43, 43])
        XCTAssertEqual(down, [true, false])
    }

    @MainActor
    func testAdvancedMenuAndActualPixelsFollowSession() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        defer { remote.clear() }
        let picture = PictureView(frame: .zero)
        remote.mainPicture = picture
        remote.requestedDesktop = { CGSize(width: 5120, height: 2880) }
        let menu = NSMenu()
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        XCTAssertNil(menu.item(withTitle: "고급 전송 설정"))
        XCTAssertTrue(menu.items.contains { $0.title.contains("요청 5120×2880") && $0.title.hasSuffix("확인 중") })
        list.macVideoLab = 1
        remote.update(list)
        picture.frameSize = CGSize(width: 3840, height: 2160)
        remote.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "주 화면 전송"))
        XCTAssertNotNil(menu.item(withTitle: "HEVC 색상"))
        XCTAssertTrue(menu.items.contains { $0.title.contains("요청 5120×2880") && $0.title.contains("수신 3840×2160") })
        let advanced = try XCTUnwrap(menu.item(withTitle: "고급 전송 설정")?.submenu)
        XCTAssertFalse(menu.items.contains { $0.title.hasPrefix("Frame ACK") })
        XCTAssertTrue(advanced.items.contains { $0.title.hasPrefix("Frame ACK") })
        XCTAssertFalse(advanced.items.contains { $0.title.hasPrefix("QoE ACK") })
        list.macFeedback = true
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        let legacy = try XCTUnwrap(menu.item(withTitle: "고급 전송 설정")?.submenu)
        XCTAssertFalse(legacy.items.contains { $0.title.hasPrefix("QoE ACK") })
        XCTAssertTrue(legacy.items.contains { $0.title.hasPrefix("그래픽 캐시") })
        list.macQoEObservation = true
        remote.update(list)
        remote.received = .c444
        remote.menuNeedsUpdate(menu)
        let full = try XCTUnwrap(menu.item(withTitle: "고급 전송 설정")?.submenu)
        let qoe = try XCTUnwrap(full.items.first { $0.title.hasPrefix("QoE ACK") })
        XCTAssertTrue(qoe.title.contains("기록"))
        XCTAssertFalse(qoe.isEnabled)
        XCTAssertTrue(full.items.contains { $0.title.hasPrefix("HEVC 요청") && $0.title.contains("4:4:4") })
        list.locked = true
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        XCTAssertNil(remote.received)
        XCTAssertNil(menu.item(withTitle: "고급 전송 설정"))
        XCTAssertFalse(menu.items.contains { $0.title.contains("요청 5120") })
    }

    @MainActor
    func testRecentAndDiscoveredMacsRespectPort() {
        let recent = MacDirectory.Row(host: "studio.local", port: 7470)
        let other = MacDirectory.Row(host: "studio.local", port: 7482)
        let found = [other, MacDirectory.Row(host: "STUDIO.local", port: 7470),
                     .init(host: "", port: 7482), .init(host: "invalid", port: 0)]
        XCTAssertEqual(MacDirectory.rows(recent: [recent], found: found), [recent, other])
    }

    @MainActor
    func testStudioMenuKeepsWindowIdentityAndHidesLockedTitles() {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        let menu = NSMenu()
        let first = WindowInfo(id: 1, title: "Same", appName: "Editor", bundleID: "test", width: 900, height: 600)
        var second = first
        second.id = 2
        var list = WindowList(macName: "Test", windows: [first, second], active: .window(2))
        func rows() -> [NSMenuItem] {
            remote.update(list)
            remote.menuNeedsUpdate(menu)
            return menu.items.filter { $0.representedObject != nil }
        }
        let all = rows()
        let groups = all.filter { $0.representedObject is String }
        XCTAssertEqual(groups.map(\.title), ["Editor · 창 2개 모두 열기"])
        XCTAssertEqual(groups.first?.representedObject as? String, "test")
        let choices = all.filter { $0.representedObject is NSNumber }
        XCTAssertEqual(all.count, groups.count + choices.count)
        XCTAssertEqual(choices.map(\.title), ["Editor — Same", "Editor — Same"])
        XCTAssertEqual(Set(choices.compactMap { ($0.representedObject as? NSNumber)?.uint32Value }), [1, 2])
        XCTAssertEqual(choices.first { $0.state == .on }?.representedObject as? NSNumber, 2)
        list.locked = true
        XCTAssertTrue(rows().isEmpty)
        XCTAssertFalse(menu.items.contains { $0.title.contains("Same") })
        list.locked = false
        list.offConsole = true
        XCTAssertTrue(rows().isEmpty)
        list.offConsole = false
        list.windows = [first]
        list.active = .desktop
        XCTAssertEqual(rows().count, 1)
        XCTAssertEqual(menu.items.first?.state, .on)
    }

    @MainActor
    func testStreamAndLanguageMenus() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        let menu = NSMenu()
        var list = WindowList(macName: "Test", windows: [], active: .desktop)
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        let unsupported = try XCTUnwrap(menu.item(withTitle: "주 화면 전송")?.submenu)
        XCTAssertTrue(unsupported.items.allSatisfy { !$0.isEnabled })
        list.macStreamPriority = true
        list.macWindowResize = true
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        let priorities = try XCTUnwrap(menu.item(withTitle: "주 화면 전송")?.submenu)
        XCTAssertEqual(priorities.items.map(\.title), ["해상도 우선", "FPS 우선"])
        XCTAssertTrue(priorities.items.allSatisfy(\.isEnabled))
        XCTAssertEqual(priorities.items.filter { $0.state == .on }.count, 1)
        let shortcuts = try XCTUnwrap(menu.item(withTitle: "한영 전환 단축키")?.submenu)
        XCTAssertEqual(shortcuts.items.map(\.title), ["MacBook 설정 따르기", "⌃ Space", "⌃⌥ Space", "전달 끄기"])
        XCTAssertEqual(shortcuts.items.filter { $0.state == .on }.count, 1)
    }

    func testInputSourceBindingFollowsMacModifiers() throws {
        let row = ["enabled": true, "value": ["type": "standard",
            "parameters": [32, 49, Int(NSEvent.ModifierFlags.control.union(.option).rawValue)]]] as [String: Any]
        let binding = try XCTUnwrap(InputBinding(entry: row))
        XCTAssertTrue(binding.matches(49, [.control, .option]))
        XCTAssertFalse(binding.matches(49, [.control]))
        XCTAssertFalse(binding.matches(49, [.control, .option, .shift]))
        XCTAssertNil(InputBinding(entry: ["enabled": false]))
    }

    func testRemoteWindowRoundTrip() {
        let initial = CGSize(width: 800, height: 600)
        let target = CGSize(width: 920, height: 650)
        var state = WindowGeometry(host: initial)
        XCTAssertNil(state.receive(initial, now: 0))
        XCTAssertTrue(state.request(target, now: 1))
        XCTAssertNil(state.receive(initial, now: 1.5))
        XCTAssertEqual(state.receive(target, now: 1.7), target)
        XCTAssertFalse(state.request(target, now: 1.8))
        XCTAssertEqual(state.receive(initial, now: 2), initial)
        XCTAssertTrue(state.request(target, now: 3))
        let snapped = CGSize(width: 918, height: 646)
        XCTAssertNil(state.receive(snapped, now: 4))
        XCTAssertEqual(state.receive(snapped, now: 5.5), snapped)
        XCTAssertNil(state.receive(snapped, now: 6))
    }

    @MainActor
    func testCompactWindowUsesTheWholeFrame() throws {
        _ = NSApplication.shared
        let size = NSSize(width: 920, height: 432)
        let window = RemoteWindows.makeWindow(size: size)
        defer { window.close() }
        window.title = "Editor — Example"
        let picture = PictureView(frame: .zero)
        window.contentView = picture
        picture.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)
        XCTAssertEqual(picture.bounds.size, window.frame.size)
        XCTAssertEqual(picture.bounds.size, size)
        XCTAssertTrue(window.styleMask.contains([.closable, .resizable, .miniaturizable]))
    }

    @MainActor
    func testHiddenWindow() throws {
        _ = NSApplication.shared
        let app = ViewerApp()
        let window = app.prepareWindow()
        let root = try XCTUnwrap(window.contentView)
        func controls(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(controls) }
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        let views = controls(root)
        let field = try XCTUnwrap(views.compactMap { $0 as? NSSecureTextField }.first)
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(field.frame.width, 100)
        let picture = try XCTUnwrap(views.compactMap { $0 as? PictureView }.first)
        let list = WindowList(macName: "Test", windows: [], active: .desktop)
        app.receive(.ready(list))
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(field.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(picture.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(picture.bounds.height, 250)
        XCTAssertGreaterThan(picture.bounds.width, 600)
        window.setContentSize(NSSize(width: 980, height: 650))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(picture.bounds.width, root.bounds.width, accuracy: 1)
        let surface = try XCTUnwrap(picture.superview as? ViewerSurface)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)
        XCTAssertTrue(window.styleMask.contains([.fullSizeContentView, .closable, .resizable, .miniaturizable]))
        XCTAssertEqual(window.frame.size, picture.bounds.size)
        let original = picture.frame
        XCTAssertEqual(picture.frame, surface.bounds)
        XCTAssertEqual(surface.bounds.size, root.bounds.size)
        XCTAssertEqual(picture.video.contentsScale, window.backingScaleFactor)
        XCTAssertTrue(surface.bounds.contains(surface.panel.frame))
        var changes = 0
        picture.changed = { changes += 1 }
        let pin = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.toolTip == "Unpin controls" })
        XCTAssertTrue(surface.pinned)
        XCTAssertEqual(pin.state, .on)
        XCTAssertFalse(surface.panel.isHidden)
        pin.performClick(nil)
        XCTAssertEqual(pin.state, .off)
        XCTAssertEqual(pin.toolTip, "Keep controls visible")
        XCTAssertTrue(surface.panel.isHidden)
        let edge = CGPoint(x: surface.bounds.midX, y: surface.bounds.maxY - 3)
        surface.track(edge)
        RunLoop.current.run(until: Date().addingTimeInterval(0.28))
        XCTAssertFalse(surface.panel.isHidden)
        pin.performClick(nil)
        XCTAssertTrue(surface.pinned)
        surface.track(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.65))
        XCTAssertFalse(surface.panel.isHidden)
        pin.performClick(nil)
        XCTAssertFalse(surface.pinned)
        surface.track(edge)
        RunLoop.current.run(until: Date().addingTimeInterval(0.28))
        XCTAssertFalse(surface.panel.isHidden)
        surface.track(.zero)
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        XCTAssertTrue(surface.panel.isHidden)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(picture.frame, original)
        XCTAssertEqual(changes, 0)
        app.receive(.retrying(1))
        app.receive(.ready(list))
        XCTAssertFalse(surface.pinned)
        app.receive(.ended("Done"))
        app.receive(.ready(list))
        XCTAssertTrue(surface.pinned)
        XCTAssertFalse(surface.panel.isHidden)
        app.receive(.ended("Done"))
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testFitIsMeasuredWhileLoginIsVisible() throws {
        _ = NSApplication.shared
        let app = ViewerApp()
        let window = app.prepareWindow()
        for size in [CGSize(width: 1120, height: 740), CGSize(width: 980, height: 650)] {
            window.setContentSize(size)
            let view = try XCTUnwrap(app.openingViewport())
            let root = try XCTUnwrap(window.contentView)
            let pixels = root.convertToBacking(root.bounds).size
            XCTAssertEqual(view.width * 2, pixels.width, accuracy: 1)
            XCTAssertEqual(view.height * 2, pixels.height, accuracy: 1)
        }
    }

    @MainActor
    func testRetinaStatusAndMenu() throws {
        _ = NSApplication.shared
        let app = ViewerApp()
        let window = app.prepareWindow()
        let root = try XCTUnwrap(window.contentView)
        var list = WindowList(macName: "Mac", windows: [], active: .desktop)
        list.desktopDisplays = 2
        list.desktopDisplay = 1
        list.desktopVirtual = 2
        list.desktopByName = DesktopDisplays.byNameGeneration
        let config = StreamSettings(maxFPS: 60, bitrate: 4_000_000, captureScale: 1, prioritizeSpeed: true,
            virtualDisplay: false, directWireless: nil, sendAudio: nil, virtualDesktop: true, virtualDesktopApps: nil)
        var state = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                      softwareEncoder: false, sessionPaired: true)
        state.virtualDesktopState = VirtualDesktopState(available: true, shown: false, size: "2560x1440@2")
        app.receive(.ready(list))
        app.receive(.settings(state))
        app.receive(.video(width: 1920, height: 954, received: 10, mbps: 0.2))
        root.layoutSubtreeIfNeeded()
        let surface = try XCTUnwrap(root.subviews.compactMap { $0 as? ViewerSurface }.first)
        let stack = try XCTUnwrap(surface.panel.subviews.compactMap { $0 as? NSStackView }.first)
        let label = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        let button = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first { $0.numberOfItems == 5 })
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(label.stringValue.contains("1920×954 · Standard"))
        XCTAssertTrue(button.item(at: 4)?.state == .off)
        state.settings.captureScale = 2
        app.receive(.settings(state))
        app.receive(.video(width: 3840, height: 1908, received: 30, mbps: 3))
        XCTAssertTrue(label.stringValue.contains("3840×1908 · Retina on"))
        let fit = try XCTUnwrap(app.openingViewport())
        let matching = ViewerSession.Event.video(width: Int(2 * fit.width), height: Int(2 * fit.height), received: 30, mbps: 3)
        app.receive(matching)
        XCTAssertEqual(button.item(at: 0)?.title, "Retina")
        XCTAssertEqual(button.item(at: 2)?.state, .off)
        list.desktopDisplay = 2
        state.virtualDesktopState?.shown = true
        app.receive(.ready(list))
        app.receive(.settings(state))
        app.receive(matching)
        XCTAssertEqual(button.item(at: 0)?.title, "Virtual Fit")
        XCTAssertEqual(button.item(at: 2)?.state, .on)
        XCTAssertEqual(button.item(at: 1)?.state, .off)
        app.receive(.video(width: 5120, height: 2880, received: 30, mbps: 4))
        XCTAssertEqual(button.item(at: 0)?.title, "Retina")
        XCTAssertEqual(button.item(at: 2)?.state, .off)
        XCTAssertTrue(label.stringValue.contains("5120×2880 · Retina 2×"))
        // The host omits the display picker when the virtual display is the only screen.
        list.desktopDisplays = nil
        list.desktopDisplay = nil
        list.desktopVirtual = nil
        state.virtualDesktopState?.size = "1600x900@2"
        app.receive(.ready(list))
        app.receive(.settings(state))
        app.receive(.video(width: 3200, height: 1800, received: 30, mbps: 4))
        XCTAssertTrue(label.stringValue.contains("3200×1800 · Retina 2×"))
        for width in [800, 1120, 2000] {
            root.setFrameSize(NSSize(width: width, height: 700))
            window.setContentSize(NSSize(width: width, height: 700))
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(surface.bounds.contains(surface.panel.frame))
            XCTAssertGreaterThanOrEqual(label.frame.width, 120)
            if let output = ProcessInfo.processInfo.environment["VIEWER_LAYOUT_PREVIEW"], width == 1120,
               let rep = surface.panel.bitmapImageRepForCachingDisplay(in: surface.panel.bounds) {
                surface.panel.cacheDisplay(in: surface.panel.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
            }
            print("Viewer", root.frame.width, "Overlay width", surface.panel.frame.width, "height", surface.panel.frame.height, "stats width", label.frame.width)
        }
        list.locked = true
        app.receive(.ready(list))
        XCTAssertFalse(button.isEnabled)
        app.receive(.ended("Done"))
    }
}

extension WindowTests {
    @MainActor
    func testServiceMenuAndLockedAppNames() throws {
        _ = NSApplication.shared
        let windows = RemoteWindows()
        let menu = NSMenu()
        var list = WindowList(macName: "Test", windows: [], active: .desktop)
        list.clipboard = 1
        windows.update(list)
        windows.menuNeedsUpdate(menu)
        func option(_ label: String) throws -> NSMenuItem {
            let tools = try XCTUnwrap(menu.item(withTitle: "Mac 연결 옵션")?.submenu)
            return try XCTUnwrap(tools.item(withTitle: label))
        }
        XCTAssertFalse(try option("클립보드 이미지 양방향 공유").isEnabled)
        XCTAssertEqual(try option("이 Mac에서 복사한 텍스트 자동 전송").state, .off)
        XCTAssertEqual(try option("Studio에서 복사한 텍스트 받기").state, .off)
        XCTAssertNotNil(try option("이 Mac 로그인 시 Viewer 시작"))
        list.clipboard = 2
        windows.update(list)
        windows.receive(.applications([AppInfo(name: "Fixture", bundleID: "invalid.fixture")]))
        windows.menuNeedsUpdate(menu)
        XCTAssertTrue(try option("클립보드 이미지 양방향 공유").isEnabled)
        let item = try option("Studio에서 앱 실행 허용 · 이 연결만")
        XCTAssertTrue(item.isEnabled)
        XCTAssertEqual(item.state, .off)
        XCTAssertNil(menu.item(withTitle: "Studio 앱 열기"))
        list.locked = true
        windows.update(list)
        windows.menuNeedsUpdate(menu)
        XCTAssertFalse(try option("Studio에서 앱 실행 허용 · 이 연결만").isEnabled)
        XCTAssertFalse(try option("클립보드 이미지 양방향 공유").isEnabled)
        XCTAssertNil(menu.item(withTitle: "Studio 앱 열기"))
    }
}

extension WindowTests {
    @MainActor
    func testSourceTitlesClearedAtSessionBoundaries() throws {
        _ = NSApplication.shared
        let app = ViewerApp()
        let window = app.prepareWindow()
        let root = try XCTUnwrap(window.contentView)
        func controls(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(controls) }
        let popups = controls(root).compactMap { $0 as? NSPopUpButton }
        let marker = "Fixture Window 83"
        func containsMarker() -> Bool { popups.contains { $0.itemTitles.contains { $0.contains(marker) } } }
        let item = WindowInfo(id: 1, title: marker, appName: "Test", bundleID: "test", width: 800, height: 600)
        for boundary in ["locked", "offConsole", "retry", "ended"] {
            var list = WindowList(macName: "Fixture", windows: [item], active: .desktop)
            app.receive(.ready(list))
            XCTAssertTrue(containsMarker())
            switch boundary {
            case "retry": app.receive(.retrying(1))
            case "ended": app.receive(.ended("Done"))
            default:
                list.locked = boundary == "locked"
                list.offConsole = boundary == "offConsole"
                app.receive(.ready(list))
            }
            XCTAssertFalse(containsMarker(), boundary)
        }
        XCTAssertFalse(window.isVisible)
    }
}
