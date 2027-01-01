import AVFoundation
import XCTest
import StreamProtocol
@testable import MacViewerKit

final class ViewerTests: XCTestCase {
    @MainActor
    func testVirtualStartIsOneShotAndOptIn() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let fit = Picture.viewport(mode: .fit, pixels: CGSize(width: 2240, height: 1480), screen: nil, fps: 60)
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer), initialFit: fit) { _ in }
        XCTAssertEqual(viewer.takeHello(version: nil).desktopStart, DesktopDisplays.startOutright)
        XCTAssertNil(viewer.takeHello(version: nil).desktopStart)
        let plain = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                  sink: VideoSink(renderer: layer.sampleBufferRenderer)) { _ in }
        XCTAssertNil(plain.takeHello(version: nil).desktopStart)
    }

    func testPriorityKeepsDesktopAndRecovers() {
        var delay = LinkPressure()
        delay.observe(rtt: 0.020, at: 0)
        delay.observe(rtt: 0.120, at: 0.25)
        XCTAssertEqual(delay.level, 0)
        delay.observe(rtt: 0.123, at: 0.50)
        XCTAssertEqual(delay.level, 1)
        var view = Viewport(width: 2560, height: 1440, scale: nil)
        view.congestionLevel = delay.level
        XCTAssertFalse(MacStreamRate(viewport: view).paceText)
        view.preferMotion = false
        let text = MacStreamRate(viewport: view)
        XCTAssertTrue(text.paceText)
        XCTAssertEqual(text.size(5120, 2880).0, 5120)
        view.preferMotion = true
        XCTAssertEqual(MacStreamRate(viewport: view).size(5120, 2880).0, 2560)
        delay.observe(rtt: 0.260, at: 0.75)
        view.congestionLevel = delay.level
        let motion = MacStreamRate(viewport: view)
        XCTAssertFalse(motion.paceText)
        XCTAssertEqual(motion.size(5120, 2880).1, 720)
        XCTAssertEqual(motion.size(640, 360).0, 640)
        for t in [1.0, 3.0, 3.25, 5.25] { delay.observe(rtt: 0.021, at: t) }
        XCTAssertEqual(delay.level, 0)
        XCTAssertEqual(view.width, 2560)
        view.congestionLevel = Int.max
        XCTAssertEqual(MacStreamRate(viewport: view).raster, 0)
    }

    func testScopedResizeCompatibility() throws {
        let legacy = try XCTUnwrap(Wire.decode(WindowCommand.self, from: Data(#"{"id":2,"action":"minimize"}"#.utf8)))
        XCTAssertNil(legacy.resizeTarget)
        var cmd = WindowCommand(id: 2, action: .resize)
        cmd.widthPt = Int.max
        cmd.heightPt = 900
        XCTAssertNil(cmd.resizeTarget)
        cmd.widthPt = 1600
        XCTAssertEqual(Wire.decode(WindowCommand.self, from: Wire.encode(cmd))?.resizeTarget, CGSize(width: 1600, height: 900))
        cmd.id = 0
        XCTAssertNil(cmd.resizeTarget)
    }

    func testAddress() {
        XCTAssertNil(Destination(host: "", port: "7473"))
        XCTAssertNil(Destination(host: "http://localhost", port: "7473"))
        XCTAssertNil(Destination(host: "mac.local", port: "0"))
        XCTAssertNil(Destination(host: "mac.local", port: "65536"))
        XCTAssertEqual(Destination(host: "[::1]", port: "7455")?.host, "::1")
    }

    func testPairingIsolation() throws {
        let store = PairingStore(memoryOnly: true)
        let first = try XCTUnwrap(Destination(host: "HOST.local", port: "7473"))
        let second = try XCTUnwrap(Destination(host: "host.local", port: "7470"))
        let record = PairingRecord(deviceKey: Data([1]), hostPin: Data([2]))
        try store.save(record, for: first)
        XCTAssertNil(try store.read(second))
        XCTAssertEqual(try store.read(first)?.deviceKey, record.deviceKey)
    }

    func testLetterbox() {
        let r = Picture.rect(video: CGSize(width: 5120, height: 2880),
                             in: CGRect(x: 0, y: 0, width: 1200, height: 1000))
        XCTAssertEqual(r, CGRect(x: 0, y: 162.5, width: 1200, height: 675))
        XCTAssertEqual(Picture.position(CGPoint(x: 600, y: 500), in: r, dragging: false),
                       CGPoint(x: 0.5, y: 0.5))
        XCTAssertNil(Picture.position(.zero, in: r, dragging: false))
        XCTAssertEqual(Picture.position(CGPoint(x: 1500, y: -10), in: r, dragging: true), CGPoint(x: 1, y: 0))
        XCTAssertNil(Picture.position(.zero, in: .zero, dragging: true))
    }

    func testRetinaGeometry() {
        let stage = CGSize(width: 3100, height: 1880)
        for (mode, width, height) in [(Picture.Size.fit, 1550.0, 940.0), (.uhd, 1920, 1080), (.fiveK, 2560, 1440)] {
            let v = Picture.viewport(mode: mode, pixels: stage, screen: nil, fps: 60)
            XCTAssertEqual(v.width, width)
            XCTAssertEqual(v.height, height)
            XCTAssertNil(v.scale)
            XCTAssertNil(ViewportBounds.refusal(v))
            XCTAssertEqual(Wire.decode(Viewport.self, from: Wire.encode(v)), v)
        }
    }

    func testKeyMap() {
        XCTAssertEqual(KeyTable.usage[49], 0x2c)
        XCTAssertEqual(KeyTable.usage[59], 0xe0)
        XCTAssertEqual(KeyTable.usage[0], 4)
        XCTAssertEqual(KeyTable.usage[104], 0x90)
        XCTAssertNil(KeyTable.usage[65535])
        XCTAssertEqual(KeyTable.usage.count, Set(KeyTable.usage.values).count)
    }

    func testBadVideo() {
        let sink = VideoSink(renderer: AVSampleBufferDisplayLayer().sampleBufferRenderer)
        XCTAssertNil(sink.configure(Data([4, 3, 0, 4, 1])))
        XCTAssertNil(sink.configure(Data([4, 0])))
        XCTAssertFalse(sink.submit(Data([1]), key: false))
        XCTAssertTrue(sink.needsKeyframe)
    }

    func testInvalidPairingCodeStaysLocal() {
        let ended = expectation(description: "Invalid code rejected locally")
        let sink = VideoSink(renderer: AVSampleBufferDisplayLayer().sampleBufferRenderer)
        let viewer = ViewerSession(address: Destination(host: "127.0.0.1", port: "1")!,
                                   store: PairingStore(memoryOnly: true), sink: sink) { event in
            guard case .ended(let message) = event else { return XCTFail("Unexpected dial") }
            XCTAssertTrue(message.contains("code"))
            ended.fulfill()
        }
        viewer.start(code: "1")
        wait(for: [ended], timeout: 3)
    }
}
