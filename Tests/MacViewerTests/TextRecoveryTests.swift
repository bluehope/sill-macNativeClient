#if DEBUG
import AVFoundation
import StreamProtocol
import XCTest
@testable import MacViewerKit

final class TextRecoveryTests: XCTestCase {
    @MainActor
    func testLostFinalPictureAndLateDetail() throws {
        try replayLoss(cached: false)
    }

    @MainActor
    func testLostFinalPictureAndLateReference() throws {
        try replayLoss(cached: true)
    }

    @MainActor
    private func replayLoss(cached: Bool) throws {
        let layers = [AVSampleBufferDisplayLayer(), AVSampleBufferDisplayLayer()]
        defer { withExtendedLifetime(layers) {} }
        let sinks = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        var events = [String]()
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sinks[0]) {
            if case .detail(let source, let patch) = $0 {
                let surface = source == .desktop ? "desktop" : "window"
                events.append(surface + (patch.map { " \($0.region.width)" } ?? " clear"))
            }
        }
        var requests = 0
        viewer.inspectReplaySend = { if $0 == .keyframeRequest { requests += 1 } }
        func send(_ kind: StreamMessageKind, _ payload: Data, _ stamp: Double = 1, key: Bool = false) throws {
            let message = StreamMessage(kind: kind, timestamp: stamp, isKeyframe: key, payload: payload)
            let bytes = message.serialized().prefix(StreamMessage.headerLength)
            viewer.replay(try XCTUnwrap(StreamMessage.parseHeader(bytes)), payload)
        }
        func source(_ active: StreamSource) throws {
            let item = WindowInfo(id: 7, title: "Fixture", appName: "Fixture", bundleID: "qa", width: 512, height: 256)
            var list = WindowList(macName: "Fixture", windows: [item], active: active)
            list.macVideoLab = 1
            list.macProgress = true
            list.macFeedback = true
            try send(.windowList, Wire.encode(list))
        }
        func patch(_ width: Int) -> TextPatch {
            TextPatch(region: Focus(x: 0, y: 0, width: width, height: 512),
                      bgra: Data(repeating: 72, count: Detail.byteCount))
        }
        let initial = try hevcSample(width: 1024, height: 512)
        let resized = try hevcSample(width: 1280, height: 512)
        let old = try XCTUnwrap(patch(1024).encoded())
        let new = try XCTUnwrap(patch(1280).encoded())
        viewer.color(.c444)
        viewer.progressive(true)
        viewer.feedback(qoe: false, cache: true)
        let settings = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                      virtualDisplay: false, directWireless: false, sendAudio: false,
                                      virtualDesktop: true, virtualDesktopApps: false)
        try send(.hostSettings, Wire.encode(HostSettingsState(settings: settings, persistent: false,
            virtualDisplayAvailable: true, softwareEncoder: true, sessionPaired: true)))
        try source(.desktop)
        try send(.parameterSets, initial.0.encoded())
        try send(.frame, initial.1, 1, key: true)
        try send(.macText, old, 1)
        XCTAssertEqual(events, ["desktop 1024"])
        try send(.frame, initial.1, 2, key: true)
        XCTAssertEqual(events, ["desktop 1024", "desktop clear"])
        events.removeAll()
        // Frame 3 never arrives. Its patch alone cannot advance the base.
        try send(.macText, old, 3)
        let progress = [UInt64(1).bigEndian, Double(3).bitPattern.bigEndian].withUnsafeBytes { Data($0) }
        let before = requests
        try send(.macProgress, progress)
        RunLoop.current.run(until: Date().addingTimeInterval(0.85))
        try send(.macProgress, progress)
        XCTAssertEqual(requests, before + 1)
        var cache = TextRegionCache()
        cache.remember(patch(1024), stamp: 1)
        let ref = try XCTUnwrap(cache.reference(patch(1024)))
        if cached { try send(.macTextRef, ref, 2) }
        else { try send(.macText, old, 2) }
        XCTAssertEqual(events, [], "Never reapply obsolete detail during repair")
        events.removeAll()
        try send(.frame, initial.1, 3)
        try send(.macText, old, 3)
        XCTAssertEqual(events, [])
        events.removeAll()
        try send(.parameterSets, initial.0.encoded())
        try send(.frame, initial.1, 4, key: true)
        try send(.macText, old, 3)
        XCTAssertEqual(events, [])
        try send(.macText, old, 4)
        try send(.macText, old, 4)
        XCTAssertEqual(events, ["desktop 1024"])

        // An identical size must not make a desktop patch routable to a window.
        viewer.attach(sinks[1], to: 7)
        viewer.select(.window(7))
        try send(.macText, old, 4)
        try source(.window(7))
        try send(.parameterSets, initial.0.encoded())
        try send(.frame, initial.1, 5, key: true)
        try send(.macText, old, 4)
        XCTAssertEqual(events, ["desktop 1024", "desktop clear"])
        try send(.macText, old, 5)
        XCTAssertEqual(events.last, "window 1024")
        events.removeAll()
        try send(.parameterSets, resized.0.encoded())
        try send(.macText, old, 5)
        try send(.frame, resized.1, 6, key: true)
        try send(.macText, old, 6)
        try send(.macTextRef, ref, 6)
        XCTAssertEqual(events, ["window clear"])
        try send(.macText, new, 6)
        XCTAssertEqual(events, ["window clear", "window 1280"])
    }
}
#endif
