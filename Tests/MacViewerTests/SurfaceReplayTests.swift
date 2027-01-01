#if DEBUG
import AVFoundation
import StreamProtocol
import XCTest
@testable import MacViewerKit

final class SurfaceReplayTests: XCTestCase {
    @MainActor
    func testRoutingOcclusionAndLock() throws {
        let layers = (0..<4).map { _ in AVSampleBufferDisplayLayer() }
        defer { withExtendedLifetime(layers) {} }
        let sinks = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
        var admitted = [Int](repeating: 0, count: sinks.count)
        for (index, sink) in sinks.enumerated() {
            sink.inspectKeyframe = { _ in admitted[index] += 1 }
        }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sinks[0]) { _ in }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .macSurfaceFrame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        let item = WindowInfo(id: 1, title: "Fixture", appName: "Test", bundleID: "test", width: 2560, height: 1440)
        var list = WindowList(macName: "Fixture", windows: [item], active: .desktop)
        list.macSurfaces = true
        try deliver(.windowList, Wire.encode(list))
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false, virtualDesktop: true, virtualDesktopApps: false)
        var settings = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                         softwareEncoder: true, sessionPaired: false)
        try deliver(.hostSettings, Wire.encode(settings))
        let window = MacSurface(window: 1, width: 0, height: 0)
        let first = MacSurface(slot: 1, width: 5120, height: 2880)
        let second = MacSurface(slot: 2, width: 5120, height: 2880, motion: true)
        viewer.attach(sinks[1], to: 1)
        viewer.attachDisplay(sinks[2], slot: 1)
        viewer.attachDisplay(sinks[3], slot: 2)
        viewer.requestSurfaces([window, first, second])
        var reported = [UInt32: StudioColor]()
        viewer.configureServices(sound: false) { event in
            if case .displayColor(let spec, let mode) = event, let slot = spec.slot { reported[slot] = mode }
        }
        let unit = try fiveKSample()
        func replay(_ spec: MacSurface) throws {
            try deliver(.macSurfaceFrame, SurfacePacket(key: spec.key, config: unit.0.encoded(), frame: unit.1).encode())
        }
        try replay(first)
        XCTAssertEqual(admitted, [0,0,0,0])
        XCTAssertTrue(reported.isEmpty)
        settings.sessionPaired = true
        try deliver(.hostSettings, Wire.encode(settings))
        try replay(window)
        try replay(first)
        try replay(second)
        XCTAssertEqual(admitted, [0,1,1,1])
        XCTAssertEqual(reported, [1: .c420, 2: .c420])
        // A key from the previous resolution can arrive after a new request.
        let smaller = MacSurface(slot: 1, width: 3840, height: 2160)
        viewer.requestSurfaces([window, smaller, second])
        try replay(first)
        XCTAssertEqual(admitted, [0,1,1,1])
        var changes = 0
        viewer.inspectReplaySend = { if $0 == .macSurfaces { changes += 1 } }
        for width in [1200, 1600, 1800] {
            list.windows[0].width = width
            try deliver(.windowList, Wire.encode(list))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        try deliver(.windowList, Wire.encode(list))
        XCTAssertEqual(changes, 2)
        list.windows[0].title = "Changed title"
        try deliver(.windowList, Wire.encode(list))
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        try deliver(.windowList, Wire.encode(list))
        XCTAssertEqual(changes, 2)
        var hidden = first
        hidden.visible = false
        viewer.requestSurfaces([hidden, second])
        try replay(window)
        try replay(first)
        try replay(second)
        XCTAssertEqual(admitted, [0,1,1,2])
        list.locked = true
        try deliver(.windowList, Wire.encode(list))
        try replay(second)
        XCTAssertEqual(admitted, [0,1,1,2])
        XCTAssertTrue(sinks[3].needsKeyframe)
    }
}
#endif

#if DEBUG
extension SurfaceReplayTests {
    @MainActor
    func testServiceConsentAndLockReset() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { _ in }
        var sent = [StreamMessageKind]()
        viewer.inspectReplaySend = { sent.append($0) }
        var text = 0, menu = 0
        viewer.configureServices(sound: false) { service in
            switch service {
            case .clipboard: text += 1
            case .menu: menu += 1
            default: break
            }
        }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.clipboard = 1
        list.gestures = TrackpadGesture.generation
        try deliver(.windowList, Wire.encode(list))
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false, virtualDesktop: true, virtualDesktopApps: false)
        let state = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                      softwareEncoder: true, sessionPaired: true)
        func receive() throws {
            try deliver(.clipboard, Wire.encode(Clipboard(text: "fixture")))
            try deliver(.macMenu, Wire.encode(MacMenu(version: 1, menus: [])))
        }
        func enable() {
            viewer.clipboard(receive: true)
            viewer.menu(FetchMenu(), press: false)
            for name in TrackpadGesture.names + ["invalid"] { viewer.gesture(name, from: .desktop) }
            viewer.gesture(TrackpadGesture.swipeRight, from: .window(1))
        }
        enable()
        try deliver(.hostSettings, Wire.encode(state))
        try receive()
        XCTAssertEqual([text, menu], [0, 0])
        XCTAssertFalse(sent.contains(.gesture))
        let unit = try hevcSample(width: 1024, height: 512)
        try deliver(.parameterSets, unit.0.encoded())
        try deliver(.frame, unit.1)
        enable()
        try receive()
        XCTAssertEqual([text, menu], [1, 1])
        XCTAssertEqual(sent.filter { $0 == .gesture }.count, 6)
        list.locked = true
        try deliver(.windowList, Wire.encode(list))
        enable()
        try receive()
        list.locked = false
        try deliver(.windowList, Wire.encode(list))
        try receive()
        XCTAssertEqual([text, menu], [1, 1])
        XCTAssertEqual(sent.filter { $0 == .gesture }.count, 6)
        XCTAssertEqual(sent.filter { $0 == .fetchMenu }.count, 1)
        XCTAssertEqual(sent.filter { $0 == .clipboard }.count, 2)
    }
}
#endif

#if DEBUG
extension SurfaceReplayTests {
    @MainActor
    func testAppListAndClipboardConsentAreSessionLocal() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { _ in }
        var sent = [StreamMessageKind]()
        viewer.inspectReplaySend = { sent.append($0) }
        var text = 0, images = 0, apps = [AppInfo]()
        viewer.configureServices(sound: false) { service in
            switch service {
            case .clipboard: text += 1
            case .clipboardImage: images += 1
            case .applications(let entries): apps = entries
            default: break
            }
        }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: false, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.clipboard = 2
        let app = AppInfo(name: "Test", bundleID: "example.invalid.fixture")
        let appList = Wire.encode([app, app])
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false,
                                    virtualDesktop: true, virtualDesktopApps: false)
        var settings = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                         softwareEncoder: true, sessionPaired: true)
        let image = Data([0xFF, 0xD8, 0xFF])
        func receive() throws {
            try deliver(.clipboard, Wire.encode(Clipboard(text: "fixture")))
            try deliver(.clipboard, Wire.encode(Clipboard(image: image)))
            try deliver(.clipboard, Wire.encode(Clipboard(text: "mixed", image: image)))
            try deliver(.clipboard, Wire.encode(Clipboard(image: Data([0]))))
        }
        try deliver(.appList, appList)
        try deliver(.windowList, Wire.encode(list))
        XCTAssertTrue(apps.isEmpty)
        try deliver(.hostSettings, Wire.encode(settings))
        XCTAssertEqual(apps, [app])
        viewer.launchApplication(app.bundleID)
        viewer.enableAppLaunch(true)
        viewer.launchApplication("unknown")
        viewer.launchApplication(app.bundleID)
        viewer.clipboard(receive: false, images: true)
        try receive()
        XCTAssertEqual(sent.filter { $0 == .launchApp }.count, 1)
        XCTAssertEqual([text, images], [0,1])
        list.clipboard = 1
        try deliver(.windowList, Wire.encode(list))
        try receive()
        list.clipboard = 2
        try deliver(.windowList, Wire.encode(list))
        try receive()
        XCTAssertEqual([text, images], [0,1])
        viewer.clipboard(receive: true, images: true)
        try receive()
        XCTAssertEqual([text, images], [1,2])
        list.locked = true
        try deliver(.windowList, Wire.encode(list))
        try deliver(.appList, appList)
        viewer.launchApplication(app.bundleID)
        try receive()
        XCTAssertTrue(apps.isEmpty)
        list.locked = false
        try deliver(.windowList, Wire.encode(list))
        try deliver(.appList, appList)
        viewer.launchApplication(app.bundleID)
        try receive()
        XCTAssertEqual([text, images], [1,2])
        XCTAssertEqual(sent.filter { $0 == .launchApp }.count, 1)
        viewer.enableAppLaunch(true)
        viewer.clipboard(receive: true, images: true)
        settings.sessionPaired = false
        try deliver(.hostSettings, Wire.encode(settings))
        settings.sessionPaired = true
        try deliver(.hostSettings, Wire.encode(settings))
        viewer.launchApplication(app.bundleID)
        try receive()
        XCTAssertTrue(apps.isEmpty)
        XCTAssertEqual(sent.filter { $0 == .launchApp }.count, 1)
        XCTAssertEqual([text, images], [1,2])
    }
}
#endif

#if DEBUG
extension SurfaceReplayTests {
    /// A Host can stop offering extra displays without dropping its main stream.
    @MainActor
    func testExtensionsRequireCurrentAdvertisement() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { _ in }
        var sent = [StreamMessageKind]()
        viewer.inspectReplaySend = { sent.append($0) }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: false, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        try deliver(.windowList, Wire.encode(list))
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false, virtualDesktop: true, virtualDesktopApps: false)
        let state = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                      softwareEncoder: true, sessionPaired: true)
        try deliver(.hostSettings, Wire.encode(state))
        let four = MacSurface(slot: 1, width: 3840, height: 2160)
        func exercise() -> [MacSurface] {
            viewer.requestSurfaces([four])
            viewer.liveDrop(MacDrag("move", id: 1, source: .desktop))
            viewer.refreshPicture()
            return viewer.replaySurfaces // Drain the serial queue before reading sent.
        }
        XCTAssertTrue(exercise().isEmpty)
        XCTAssertFalse(sent.contains { (200...209).contains($0.rawValue) })
        list.macSurfaces = true
        list.macFileDrag = true
        try deliver(.windowList, Wire.encode(list))
        XCTAssertEqual(exercise(), [four])
        XCTAssertTrue(sent.contains(.macSurfaces))
        XCTAssertTrue(sent.contains(.macFileDrag))
        sent.removeAll()
        list.macSurfaces = nil
        list.macFileDrag = nil
        try deliver(.windowList, Wire.encode(list))
        XCTAssertTrue(exercise().isEmpty)
        XCTAssertFalse(sent.contains { (200...209).contains($0.rawValue) })
        viewer.replayDisconnect()
        XCTAssertTrue(viewer.replaySurfaces.isEmpty)
    }
}
#endif

#if DEBUG
extension SurfaceReplayTests {
    @MainActor
    func testDesktopBoundaryClearsFrameAndDetail() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        var overlay = [Bool]()
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) {
            if case .detail(.desktop, let patch) = $0 { overlay.append(patch != nil) }
        }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        let unit = try hevcSample(width: 1024, height: 512)
        let patch = TextPatch(region: Focus(x: 0, y: 0, width: 1024, height: 512),
                              bgra: Data(repeating: 32, count: Detail.byteCount))
        let data = try XCTUnwrap(patch.encoded())
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false, virtualDesktop: true, virtualDesktopApps: false)
        let settings = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                         softwareEncoder: true, sessionPaired: true)
        var misses = 0
        viewer.inspectReplaySend = { if $0 == .macTextMiss { misses += 1 } }
        var store = TextRegionCache()
        store.remember(patch, stamp: 1)
        let reference = try XCTUnwrap(store.reference(patch))
        viewer.feedback(qoe: false, cache: true)
        viewer.color(.c444)
        viewer.progressive(true)
        for boundary in ["locked", "offConsole", "disconnect", "display"] {
            var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
            if boundary == "display" {
                list.desktopDisplays = 2
                list.desktopDisplay = 1
                list.locked = false
                list.offConsole = false
            }
            list.macVideoLab = 1
            list.macFeedback = true
            try deliver(.hostSettings, Wire.encode(settings))
            try deliver(.windowList, Wire.encode(list))
            try deliver(.parameterSets, unit.0.encoded())
            try deliver(.frame, unit.1)
            try deliver(.macText, data)
            XCTAssertFalse(sink.needsKeyframe)
            XCTAssertEqual(overlay, [true])
            // The same reference works within a single desktop session.
            try deliver(.frame, unit.1)
            try deliver(.macTextRef, reference)
            XCTAssertEqual(overlay, [true, false, true])
            overlay.removeFirst(2)
            if boundary == "disconnect" {
                viewer.replayDisconnect()
            } else {
                if boundary == "display" { list.desktopDisplay = 2 }
                list.locked = boundary == "locked"
                list.offConsole = boundary == "offConsole"
                try deliver(.windowList, Wire.encode(list))
            }
            try deliver(.macText, data)
            XCTAssertEqual(overlay, [true, false], boundary)
            XCTAssertTrue(sink.needsKeyframe, boundary)
            XCTAssertFalse(sink.hasSubmittedFrame, boundary)
            if boundary != "display" {
                list.locked = nil
                list.offConsole = nil
            }
            try deliver(.windowList, Wire.encode(list))
            try deliver(.hostSettings, Wire.encode(settings))
            try deliver(.parameterSets, unit.0.encoded())
            try deliver(.frame, unit.1)
            let prior = misses
            try deliver(.macTextRef, reference)
            XCTAssertEqual(misses, prior + 1, boundary)
            XCTAssertEqual(overlay, [true, false], boundary)
            overlay.removeAll()
        }
    }
}
#endif

#if DEBUG
extension SurfaceReplayTests {
    @MainActor
    func testDesktopReleaseDuringFormatChange() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { _ in }
        var edges = 0
        viewer.inspectReplaySend = { if $0 == .input { edges += 1 } }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        let first = try hevcSample(width: 1024, height: 512)
        let resized = try hevcSample(width: 640, height: 400)
        let list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        try deliver(.windowList, Wire.encode(list))
        try deliver(.parameterSets, first.0.encoded())
        try deliver(.frame, first.1)
        viewer.input(.key(hidUsage: 0xe1, down: true, modifiers: 0))
        try deliver(.parameterSets, resized.0.encoded())
        XCTAssertTrue(sink.needsKeyframe)
        XCTAssertEqual(edges, 1)
        viewer.input(.key(hidUsage: 0xe1, down: false, modifiers: 0))
        try deliver(.frame, resized.1)
        XCTAssertEqual(edges, 2)
        XCTAssertFalse(sink.needsKeyframe)
    }
}
#endif

#if DEBUG
extension SurfaceReplayTests {
    @MainActor
    func testInputBelongsToCurrentRenderer() throws {
        let layers = (0..<4).map { _ in AVSampleBufferDisplayLayer() }
        defer { withExtendedLifetime(layers) {} }
        let sinks = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sinks[0]) { _ in }
        let item = WindowInfo(id: 1, title: "Fixture", appName: "Test", bundleID: "test", width: 960, height: 540)
        var list = WindowList(macName: "Test", windows: [item], active: .desktop)
        list.macSurfaces = true
        list.gestures = TrackpadGesture.generation
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false,
                                    virtualDesktop: true, virtualDesktopApps: false)
        let auth = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                     softwareEncoder: true, sessionPaired: true)
        var sent = [StreamMessageKind](), notices = 0
        viewer.inspectReplaySend = { if [.input, .gesture, .macSurfaceInput].contains($0) { sent.append($0) } }
        viewer.configureServices(sound: false) {
            if case .surface(_, let size) = $0, size != nil { notices += 1 }
        }
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame || kind == .macSurfaceFrame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        func check(_ expected: [StreamMessageKind], line: UInt = #line) {
            viewer.input(.inputSource(language: nil), from: .window(1))
            viewer.gesture(TrackpadGesture.swipeRight, from: .window(1))
            viewer.surfaceInput(.inputSource(language: nil), slot: 1)
            _ = viewer.replaySurfaces
            XCTAssertEqual(sent, expected, line: line)
            sent.removeAll()
        }
        list.inputSource = InputSource.generation
        try deliver(.hostSettings, Wire.encode(auth))
        try deliver(.windowList, Wire.encode(list))
        let display = MacSurface(slot: 1, width: 1920, height: 1080)
        let sample = try hevcSample(width: 1920, height: 1080)
        let key = SurfacePacket(key: display.key, config: sample.0.encoded(), frame: sample.1).encode()
        viewer.attachDisplay(sinks[1], slot: 1)
        viewer.requestSurfaces([display])
        viewer.attach(sinks[2], to: 1)
        viewer.select(.window(1))
        list.active = .window(1)
        try deliver(.windowList, Wire.encode(list))
        check([])
        try deliver(.macSurfaceFrame, key)
        check([.macSurfaceInput])
        try deliver(.parameterSets, sample.0.encoded())
        try deliver(.frame, sample.1)
        check([.input, .gesture, .macSurfaceInput])
        viewer.attachDisplay(sinks[3], slot: 1)
        check([.input, .gesture])
        XCTAssertFalse(sinks[1].hasSubmittedFrame)
        try deliver(.macSurfaceFrame, key)
        try deliver(.macSurfaceFrame, key)
        XCTAssertEqual(notices, 2, "Same-size replacement needs one new notification")
        viewer.attach(nil, to: 1)
        viewer.attach(sinks[2], to: 1)
        check([.macSurfaceInput])
        try deliver(.parameterSets, sample.0.encoded())
        try deliver(.frame, sample.1)
        check([.input, .gesture, .macSurfaceInput])
        list.locked = true
        list.active = .desktop
        try deliver(.windowList, Wire.encode(list))
        check([])
        XCTAssertTrue(sinks.allSatisfy { !$0.hasSubmittedFrame })
    }
}
#endif
