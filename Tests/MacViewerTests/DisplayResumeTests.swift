#if DEBUG
import AppKit
import AVFoundation
import StreamProtocol
@testable import MacViewerKit
@testable import SillViewer
import XCTest

/// The real AppKit menu, delegates, session queue and HEVC sink run without
/// ordering any window on screen, grabbing a shortcut or touching a host.
@MainActor
private final class OffscreenDisplay: NSWindow {
    var exposed = true
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { exposed ? .visible : [] }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
}

final class DisplayResumeTests: XCTestCase {
    @MainActor
    func testRejectedDisplayChangeRestoresOnlyConfirmedSlot() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        var windows = [OffscreenDisplay]()
        remote.makeDisplayWindow = {
            let w = OffscreenDisplay(contentRect: NSRect(x: 0, y: 0, width: 920, height: 540),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            w.isReleasedWhenClosed = false
            windows.append(w)
            return w
        }
        defer { remote.clear() }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        remote.receive(.workspace(UUID().uuidString))
        remote.update(list)
        func controls() throws -> NSMenu {
            let menu = NSMenu()
            remote.menuNeedsUpdate(menu)
            return try XCTUnwrap(menu.item(withTitle: "가상 디스플레이 및 배경 창")?.submenu)
        }
        func choose(_ title: String, on screen: String? = nil) throws {
            var menu = try controls()
            if let screen { menu = try XCTUnwrap(menu.item(withTitle: screen)?.submenu) }
            let item = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        try choose("＋ 가상 디스플레이 추가 · 3840×2160")
        try choose("＋ 가상 디스플레이 추가 · 2560×1440")
        let first = "화면 1 · 3840×2160"
        let second = "화면 2 · 2560×1440"
        let five = "화면 1 · 5120×2880"
        let initial = MacSurface(slot: 1, width: 3840, height: 2160)
        let larger = MacSurface(slot: 1, width: 5120, height: 2880)
        let size = CGSize(width: 3840, height: 2160)
        remote.receive(.surface(initial, size))
        try choose("5120×2880", on: first)
        remote.receive(.surface(initial, nil))
        remote.receive(.surface(larger, size))
        XCTAssertNotNil(try controls().item(withTitle: five))
        remote.receive(.surface(larger, nil))
        XCTAssertNotNil(try controls().item(withTitle: first))
        XCTAssertEqual(windows.count, 2)
        let picture = try XCTUnwrap(windows.first?.contentView as? PictureView)
        XCTAssertEqual(picture.frameSize, .zero)
        remote.receive(.surface(initial, size))
        XCTAssertEqual(picture.frameSize, size)
        try choose("5120×2880", on: first)
        remote.receive(.surface(larger, nil))
        remote.receive(.surface(initial, nil))
        XCTAssertNil(try controls().item(withTitle: first))
        XCTAssertNotNil(try controls().item(withTitle: second))
        try choose("＋ 가상 디스플레이 추가 · 5120×2880")
        remote.receive(.surface(larger, nil))
        XCTAssertNil(try controls().item(withTitle: first))
        XCTAssertNil(try controls().item(withTitle: five))
        XCTAssertNotNil(try controls().item(withTitle: second))
    }

    @MainActor
    func testPanelSharesDisplayActionsAndLimit() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        defer { remote.clear() }
        remote.makeDisplayWindow = {
            let window = OffscreenDisplay(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        list.macSurfaceSlots = 1
        remote.update(list)
        func choose(_ label: String) throws {
            let panel = remote.displayPanelContent()
            XCTAssertGreaterThan(panel.fittingSize.height, 20)
            let buttons = panel.arrangedSubviews.compactMap { $0 as? NSPopUpButton }
            XCTAssertEqual(buttons.count, 1)
            let item = try XCTUnwrap(buttons.first?.menu?.item(withTitle: label))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        try choose("＋ 가상 디스플레이 추가 · 5120×2880")
        try choose("FPS 우선")
        try choose("3840×2160")
        let menu = NSMenu()
        remote.menuNeedsUpdate(menu)
        let displays = try XCTUnwrap(menu.item(withTitle: "가상 디스플레이 및 배경 창")?.submenu)
        XCTAssertNotNil(displays.item(withTitle: "가상 디스플레이 관리…"))
        let screen = try XCTUnwrap(displays.item(withTitle: "화면 1 · 3840×2160")?.submenu)
        XCTAssertEqual(screen.item(withTitle: "FPS 우선")?.state, .on)
        try choose("화면 제거")
        try choose("＋ 가상 디스플레이 추가 · 2560×1440")
        try choose("화면 제거")
    }

    @MainActor
    func testLocalLoginIsIndependentOfSessionLaunchAndSwipes() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        let picture = PictureView(frame: .zero)
        remote.mainPicture = picture
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        remote.session = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                       sink: VideoSink(renderer: picture.video.sampleBufferRenderer)) { _ in }
        defer { remote.clear() }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.gestures = TrackpadGesture.generation
        remote.update(list)
        remote.receive(.applications([AppInfo(name: "Example", bundleID: "test.fixture")]))
        let menu = NSMenu()
        func item(_ title: String) throws -> NSMenuItem {
            remote.menuNeedsUpdate(menu)
            let tools = try XCTUnwrap(menu.item(withTitle: "Mac 연결 옵션")?.submenu)
            return try XCTUnwrap(tools.item(withTitle: title))
        }
        let launch = "Studio에서 앱 실행 허용 · 이 연결만"
        let login = "이 Mac 로그인 시 Viewer 시작"
        let original = try item(login).state
        XCTAssertEqual(picture.remoteSwipe?(TrackpadGesture.swipeUp), false)
        for title in [launch, "트랙패드 쓸어넘기기 전달"] {
            let action = try item(title)
            XCTAssertTrue(action.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
        }
        XCTAssertEqual(try item(launch).state, .on)
        XCTAssertNotNil(menu.item(withTitle: "Studio 앱 열기"))
        XCTAssertEqual(picture.remoteSwipe?(TrackpadGesture.swipeUp), true)
        XCTAssertEqual(try item(login).state, original)
        list.locked = true
        remote.update(list)
        XCTAssertFalse(try item(launch).isEnabled)
        XCTAssertNil(menu.item(withTitle: "Studio 앱 열기"))
        XCTAssertEqual(picture.remoteSwipe?(TrackpadGesture.swipeUp), false)
        list.locked = false
        remote.update(list)
        XCTAssertEqual(try item(launch).state, .off)
        XCTAssertEqual(try item(login).state, original)
        XCTAssertEqual(picture.remoteSwipe?(TrackpadGesture.swipeUp), false)
    }

    @MainActor
    func testNamedLayoutRestoresTwoIndependentPolicies() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        var windows = [NSWindow]()
        remote.makeDisplayWindow = {
            let window = OffscreenDisplay(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            windows.append(window)
            return window
        }
        let id = UUID().uuidString
        let key = "Workspace." + id
        defer {
            remote.clear()
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: key + ".quality")
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        list.macStreamPriority = true
        list.desktopDisplay = 1
        remote.receive(.workspace(id))
        remote.update(list)
        func menu(_ path: String...) throws -> NSMenu {
            var m = NSMenu()
            remote.menuNeedsUpdate(m)
            for title in path { m = try XCTUnwrap(m.item(withTitle: title)?.submenu) }
            return m
        }
        func choose(_ m: NSMenu, _ label: String) throws {
            let item = try XCTUnwrap(m.item(withTitle: label))
            XCTAssertTrue(item.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        let displays = "가상 디스플레이 및 배경 창"
        let one = "화면 1 · 5120×2880"
        let two = "화면 2 · 3840×2160"
        let fit = "Virtual Fit · 창 크기 자동 맞춤"
        let main = "주 화면 전송"
        let original = remote.motion
        try choose(menu(displays), "＋ 가상 디스플레이 추가 · 5120×2880")
        try choose(menu(displays), "＋ 가상 디스플레이 추가 · 3840×2160")
        try choose(menu(displays, two), "FPS 우선")
        try choose(menu(displays, two), fit)
        let fittedView = try XCTUnwrap(windows.last?.contentView)
        let pixelsAtSelection = fittedView.convertToBacking(fittedView.bounds).size
        let initial = MacSurface(slot: 2, width: 3840, height: 2160, motion: true)
        let expected = try XCTUnwrap(initial.fitted(to: pixelsAtSelection))
        let fittedLabel = "화면 2 · " + String(expected.width) + "×" + String(expected.height)
        // No run loop turn between choosing Fit and saving the workspace.
        XCTAssertEqual(try menu(displays, fittedLabel).item(withTitle: fit)?.state, .on)
        remote.storeLayout(named: "  Writing  ")
        let bytes = try XCTUnwrap(UserDefaults.standard.data(forKey: key))
        let presets = try JSONDecoder().decode([String: Workspace].self, from: bytes)
        let saved = try XCTUnwrap(presets["Writing"])
        XCTAssertEqual(saved.fittedDisplays, [2])
        XCTAssertEqual(saved.displays?.last, expected)
        XCTAssertEqual(saved.preferences["display-1"], original)
        XCTAssertEqual(saved.displays?.map(\.motion), [false, true])
        try choose(menu(main), original ? "해상도 우선" : "FPS 우선")
        XCTAssertNotEqual(remote.motion, original)
        try choose(menu(displays, one), "FPS 우선")
        try choose(menu(displays, fittedLabel), "화면 제거")
        try choose(menu("작업 공간"), "Writing · 가상 화면 2개 복원")
        XCTAssertEqual(remote.motion, original)
        XCTAssertEqual(try menu(displays, one).item(withTitle: "해상도 우선")?.state, .on)
        XCTAssertEqual(try menu(displays, fittedLabel).item(withTitle: "FPS 우선")?.state, .on)
        XCTAssertEqual(try menu(displays, fittedLabel).item(withTitle: fit)?.state, .on)
        XCTAssertEqual(try menu(displays, one).item(withTitle: fit)?.state, .off)
        let last = try XCTUnwrap(windows.last)
        last.setContentSize(NSSize(width: 820, height: 480))
        remote.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: last))
        XCTAssertEqual(try menu(displays, fittedLabel).item(withTitle: fit)?.state, .on)
        let view = try XCTUnwrap(last.contentView)
        let pixels = view.convertToBacking(view.bounds).size
        let adjusted = try XCTUnwrap(saved.displays?.last?.fitted(to: pixels))
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        let updated = "화면 2 · " + String(adjusted.width) + "×" + String(adjusted.height)
        XCTAssertEqual(try menu(displays, updated).item(withTitle: "FPS 우선")?.state, .on)
        XCTAssertEqual(try menu(displays, one).item(withTitle: "5120×2880")?.state, .on)
        try choose(menu(displays, updated), "3840×2160")
        XCTAssertEqual(try menu(displays, two).item(withTitle: fit)?.state, .off)
        XCTAssertEqual(try menu(displays, two).item(withTitle: "FPS 우선")?.state, .on)
        remote.receive(.workspace("different-" + id))
        remote.update(list)
        XCTAssertEqual(try menu("작업 공간").items.count, 1)
    }

    // Repeat a real catalog on the serial receive queue. The windows are
    // AppKit windows, but cannot activate the test runner or capture keys.
    @MainActor
    func testWindowRetryNeedsFreshIdentityAndKey() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        remote.activate = {}
        remote.makeAppWindow = { size in
            let window = OffscreenDisplay(contentRect: CGRect(origin: .zero, size: size),
                                          styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let main = AVSampleBufferDisplayLayer()
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        var delivered = [(UInt32, Int, Int)]()
        let client = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: main.sampleBufferRenderer)) { event in
            if case .windowVideo(let id, let width, let height) = event { delivered.append((id,width,height)) }
        }
        remote.session = client
        defer { remote.clear(); remote.session = nil; withExtendedLifetime(main) {} }
        var inputs = 0, writes = 0
        client.inspectReplaySend = { kind in
            if kind == .input { inputs += 1 }
            if kind == .changeSettings || kind == .nextDisplay { writes += 1 }
        }
        func packet(_ kind: StreamMessageKind, _ data: Data) throws {
            let msg = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(msg.serialized().prefix(StreamMessage.headerLength)))
            client.replay(header, data)
            for (id, width, height) in delivered { remote.receiving(id, width: width, height: height) }
            delivered.removeAll()
        }
        let stream = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false,
                                    virtualDesktop: true, virtualDesktopApps: false)
        let auth = HostSettingsState(settings: stream, persistent: false, virtualDisplayAvailable: true,
                                     softwareEncoder: true, sessionPaired: true)
        let app = "fixture", host = UUID().uuidString
        func item(_ id: UInt32, _ title: String, _ bundle: String = "fixture") -> WindowInfo {
            WindowInfo(id: id, title: title, appName: app, bundleID: bundle, width: 480, height: 300)
        }
        var list = WindowList(macName: "Test", windows: [item(1,"A"), item(2,"B"), item(3,"C"),
                                                        item(4,"D"), item(5,"E")], active: .desktop)
        list.inputSource = InputSource.generation
        func catalog() throws {
            try packet(.windowList, Wire.encode(list))
            remote.update(list)
        }
        func pair() throws {
            try packet(.hostSettings, Wire.encode(auth))
            remote.hostOptions = auth
        }
        func cut() {
            client.replayDisconnect()
            remote.clear(retrying: true)
        }
        let key = try hevcSample(width: 960, height: 784)
        func frame() throws {
            try packet(.parameterSets, key.0.encoded())
            try packet(.frame, key.1)
        }
        remote.receive(.workspace(host))
        try pair()
        try catalog()
        for info in list.windows.reversed() { remote.show(info.id) }
        list.active = .window(1)
        try catalog()
        let first = try XCTUnwrap(remote.open[1])
        let view = try XCTUnwrap(first.contentView as? PictureView)
        func typePair(_ phase: String, expected: Int) throws {
            _ = client.replaySurfaces
            let start = inputs
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 49))
                if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
            }
            _ = client.replaySurfaces
            print("SurfaceGate", phase, inputs - start, expected)
            XCTAssertEqual(inputs - start, expected, phase)
        }
        try typePair("window-first", expected: 0)
        try packet(.parameterSets, key.0.encoded())
        try typePair("window-format", expected: 0)
        try packet(.frame, key.1)
        try typePair("window-ready", expected: 2)
        inputs = 0
        let old = view.video, position = first.frame
        XCTAssertEqual(view.frameSize.width, 960)
        cut()
        cut()
        XCTAssertNil(old.superlayer)
        XCTAssertTrue(first.title.isEmpty)
        XCTAssertTrue(view.awaitingDisplay)
        XCTAssertFalse(view.canSwitchInput)
        remote.open[2]?.close()
        // B closed locally, C changed title, D reused its ID, E appeared under a new ID.
        list.windows = [item(1,"A"), item(2,"B"), item(3,"Changed"), item(4,"D","other"), item(6,"E")]
        list.active = .desktop
        try catalog()
        try pair()
        XCTAssertTrue(first.title.isEmpty)
        remote.receive(.workspace(host))
        XCTAssertEqual(Set(remote.open.keys), [1])
        XCTAssertTrue(remote.open[1] === first)
        XCTAssertEqual(first.frame, position)
        XCTAssertTrue(first.title.contains("A"))
        remote.focus(.window(1))
        list.active = .window(1)
        try catalog()
        try typePair("window-reconnect", expected: 0)
        view.send?(.inputSource(language: nil))
        _ = client.replaySurfaces
        XCTAssertEqual(inputs, 0)
        try frame()
        XCTAssertFalse(view.awaitingDisplay)
        XCTAssertEqual(view.frameSize.width, 960)
        XCTAssertTrue(view.canSwitchInput)
        view.send?(.inputSource(language: nil))
        _ = client.replaySurfaces
        XCTAssertEqual(inputs, 1)
        try typePair("window-restored", expected: 2)
        cut()
        remote.receive(.workspace(host))
        try catalog()
        XCTAssertTrue(first.title.isEmpty)
        try pair()
        XCTAssertTrue(remote.open[1] === first)
        cut()
        remote.receive(.workspace("different"))
        try pair()
        try catalog()
        XCTAssertTrue(remote.open.isEmpty)
        XCTAssertEqual(writes, 0)
    }

    @MainActor
    func testPreserveOnlyOpenSlotsAndRequireNewVideo() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        var windows = [OffscreenDisplay]()
        remote.makeDisplayWindow = {
            let window = OffscreenDisplay(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            windows.append(window)
            return window
        }
        let main = AVSampleBufferDisplayLayer()
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let client = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: main.sampleBufferRenderer)) { _ in }
        var edges = 0
        client.inspectReplaySend = { if $0 == .macSurfaceInput { edges += 1 } }
        var services = [ViewerSession.Service]()
        client.configureServices(sound: false) { services.append($0) }
        remote.session = client
        defer { remote.clear(); remote.session = nil; withExtendedLifetime(main) {} }
        func deliver(_ kind: StreamMessageKind, _ bytes: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: true, payload: bytes)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            client.replay(header, bytes)
            for event in services { remote.receive(event) }
            services.removeAll()
        }
        let stream = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false,
                                    virtualDesktop: true, virtualDesktopApps: false)
        let auth = HostSettingsState(settings: stream, persistent: false, virtualDisplayAvailable: true,
                                     softwareEncoder: true, sessionPaired: true)
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        list.inputSource = InputSource.generation
        func catalog() throws {
            try deliver(.windowList, Wire.encode(list))
            remote.update(list)
        }
        func choose(_ label: String, in submenu: String? = nil) throws {
            let menu = NSMenu()
            remote.menuNeedsUpdate(menu)
            let controls = try XCTUnwrap(menu.item(withTitle: "가상 디스플레이 및 배경 창")?.submenu)
            let choices = try submenu.map { try XCTUnwrap(controls.item(withTitle: $0)?.submenu) } ?? controls
            let item = try XCTUnwrap(choices.item(withTitle: label))
            XCTAssertTrue(item.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        remote.receive(.workspace("test-resume"))
        try deliver(.hostSettings, Wire.encode(auth))
        remote.hostOptions = auth
        try catalog()
        let add = "＋ 가상 디스플레이 추가 · "
        try choose(add + "5120×2880")
        try choose(add + "3840×2160")
        try choose("FPS 우선", in: "화면 1 · 5120×2880")
        let first = MacSurface(slot: 1, width: 5120, height: 2880, motion: true)
        let second = MacSurface(slot: 2, width: 3840, height: 2160)
        XCTAssertEqual(client.replaySurfaces, [first, second])
        XCTAssertEqual(windows.count, 2)
        let picture = try XCTUnwrap(windows.first?.contentView as? PictureView)
        let sample = try fiveKSample()
        let key = SurfacePacket(key: first.key, config: sample.0.encoded(), frame: sample.1).encode()
        func pulse(_ phase: String, ui: PictureView? = nil, slot: UInt32 = 1, expected: Int) {
            _ = client.replaySurfaces
            let start = edges
            for event in [InputEvent.pointer(.leftDown, x: 0.5, y: 0.5), .pointer(.leftUp, x: 0.5, y: 0.5)] {
                if let ui { ui.send?(event) } else { client.surfaceInput(event, slot: slot) }
            }
            _ = client.replaySurfaces
            print("SurfaceGate", phase, edges - start, expected)
            XCTAssertEqual(edges - start, expected, phase)
        }
        pulse("display-ui-first", ui: picture, expected: 0)
        pulse("display-first", expected: 0)
        try deliver(.macSurfaceFrame, key)
        pulse("display-ready", ui: picture, expected: 2)
        pulse("display-other", slot: 2, expected: 0)
        let wrong = SurfacePacket(key: second.key, config: sample.0.encoded(), frame: sample.1).encode()
        try deliver(.macSurfaceFrame, wrong)
        pulse("display-wrong-size", slot: 2, expected: 0)
        XCTAssertTrue(picture.canSwitchInput)
        XCTAssertEqual(picture.frameSize, CGSize(width: 5120, height: 2880))
        windows[0].exposed = false
        remote.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: windows[0]))
        var hidden = first
        hidden.visible = false
        XCTAssertEqual(client.replaySurfaces, [hidden, second])
        pulse("display-hidden", expected: 0)
        windows[0].exposed = true
        try catalog()
        XCTAssertEqual(client.replaySurfaces, [first, second])
        client.replayDisconnect()
        remote.clear(retrying: true)
        remote.clear(retrying: true)
        XCTAssertFalse(picture.canSwitchInput)
        XCTAssertEqual(picture.frameSize, .zero)
        XCTAssertEqual(picture.subviews.compactMap { $0 as? NSTextField }.count, 1)
        windows[1].close()
        remote.receive(.workspace("test-resume"))
        try catalog()
        XCTAssertEqual(client.replaySurfaces, [])
        try deliver(.hostSettings, Wire.encode(auth))
        remote.hostOptions = auth
        XCTAssertEqual(client.replaySurfaces, [first])
        let oldSize = CGSize(width: 3840, height: 2160)
        remote.receive(.surface(MacSurface(slot: 1, width: 3840, height: 2160), oldSize))
        remote.receive(.surface(first, oldSize))
        XCTAssertEqual(picture.frameSize, .zero)
        XCTAssertFalse(picture.canSwitchInput)
        pulse("display-ui-reconnect", ui: picture, expected: 0)
        pulse("display-reconnect", expected: 0)
        edges = 0
        picture.send?(.inputSource(language: nil))
        try deliver(.macSurfaceFrame, key)
        XCTAssertEqual(edges, 0)
        pulse("display-restored", ui: picture, expected: 2)
        edges = 0
        XCTAssertTrue(picture.canSwitchInput)
        XCTAssertEqual(picture.frameSize.width, 5120)
        XCTAssertTrue(picture.subviews.compactMap { $0 as? NSTextField }.isEmpty)
        picture.send?(.inputSource(language: nil))
        XCTAssertEqual(client.replaySurfaces, [first])
        XCTAssertEqual(edges, 1)
        XCTAssertEqual(windows.count, 2)
        list.locked = true
        try catalog()
        list.locked = false
        try catalog()
        XCTAssertEqual(client.replaySurfaces, [])
        try choose(add + "3840×2160")
        client.replayDisconnect()
        remote.clear(retrying: true)
        remote.receive(.workspace("other-fixture"))
        try deliver(.hostSettings, Wire.encode(auth))
        remote.hostOptions = auth
        try catalog()
        XCTAssertEqual(client.replaySurfaces, [])
    }
}

extension DisplayResumeTests {
    @MainActor
    func testFullHDSlotReuseAndIndependentModes() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        defer { remote.clear() }
        remote.makeDisplayWindow = {
            let window = OffscreenDisplay(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        list.macSurfaceSlots = 6
        remote.update(list)
        func choices() -> [NSMenu] {
            remote.displayPanelContent().arrangedSubviews.compactMap { ($0 as? NSPopUpButton)?.menu }
        }
        func select(_ menu: NSMenu?, _ title: String) throws {
            let item = try XCTUnwrap(menu?.item(withTitle: title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        let add = "＋ 가상 디스플레이 추가 · "
        let sizes = ["3840×2160", "1920×1080", "2560×1440", "5120×2880", "1920×1080", "3840×2160"]
        for (offset, label) in sizes.enumerated() {
            let item = try XCTUnwrap(choices().last?.item(withTitle: add + label))
            XCTAssertEqual((item.representedObject as? MacSurface)?.slot, UInt32(offset + 1))
            try select(choices().last, add + label)
        }
        XCTAssertEqual(choices().count, 6)
        XCTAssertFalse(choices().contains { $0.item(withTitle: add + sizes[1]) != nil })
        try select(choices()[1], "화면 제거")
        let vacant = try XCTUnwrap(choices().last?.item(withTitle: add + sizes[1]))
        XCTAssertEqual((vacant.representedObject as? MacSurface)?.slot, 2)
        try select(choices().last, add + sizes[1])
        for (menu, label) in zip(choices(), sizes) {
            XCTAssertEqual(menu.item(withTitle: label)?.state, .on)
        }
        try select(choices()[0], "1920×1080")
        XCTAssertEqual(choices()[0].item(withTitle: "1920×1080")?.state, .on)
        XCTAssertEqual(choices()[5].item(withTitle: "3840×2160")?.state, .on)
    }
}

extension DisplayResumeTests {
    @MainActor
    func testPreferredColorAndIndependentSurfaceConfirmation() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        defer { remote.clear() }
        remote.makeDisplayWindow = {
            let window = OffscreenDisplay(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        list.macSurfaceSlots = 1
        remote.update(list)
        let menu = NSMenu()
        remote.menuNeedsUpdate(menu)
        XCTAssertNil(menu.item(withTitle: "HEVC 색상"))
        list.macVideoLab = 1
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        let modes = try XCTUnwrap(menu.item(withTitle: "HEVC 색상")?.submenu)
        XCTAssertEqual(modes.item(withTitle: StudioColor.c444.label)?.state, .on)
        XCTAssertEqual(modes.item(withTitle: StudioColor.c420.label)?.state, .off)
        func display() throws -> NSMenu {
            try XCTUnwrap(remote.displayPanelContent().arrangedSubviews.compactMap { ($0 as? NSPopUpButton)?.menu }.first)
        }
        let item = try XCTUnwrap(try display().item(withTitle: "＋ 가상 디스플레이 추가 · 3840×2160"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let spec = try XCTUnwrap(item.representedObject as? MacSurface)
        remote.receive(.displayColor(spec, .c420))
        XCTAssertNotNil(try display().item(withTitle: "수신 HEVC · 4:2:0 · 8-bit"))
        remote.receive(.displayColor(spec, .c444))
        XCTAssertNotNil(try display().item(withTitle: "수신 HEVC · 4:4:4 · 8-bit"))
        remote.receive(.displayColor(MacSurface(slot: 1, width: 1920, height: 1080), .c420))
        XCTAssertNil(try display().item(withTitle: "수신 HEVC · 4:2:0 · 8-bit"))
        remote.receive(.displayColor(spec, nil))
        XCTAssertNotNil(try display().item(withTitle: "수신 HEVC · 확인 중"))
        for mode in StudioColor.allCases {
            remote.menuNeedsUpdate(menu)
            let option = try XCTUnwrap(menu.item(withTitle: "HEVC 색상")?.submenu?.item(withTitle: mode.label))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(option.action), to: option.target, from: option))
            remote.menuNeedsUpdate(menu)
            XCTAssertEqual(menu.item(withTitle: "HEVC 색상")?.submenu?.item(withTitle: mode.label)?.state, .on)
        }
    }
}
#endif
