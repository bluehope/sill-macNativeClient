import AppKit
import AVFoundation
import StreamProtocol
@testable import SillViewer
@testable import MacViewerKit
import XCTest

final class DiagnosticsTests: XCTestCase {
    func testOptionalProgressSuffix() throws {
        XCTAssertTrue(MacReplies.answerProgress(Data(), unlocked: true, elapsed: 1))
        XCTAssertTrue(MacReplies.answerProgress(MacQueueStatus.query, unlocked: true, elapsed: 1))
        XCTAssertFalse(MacReplies.answerProgress(MacQueueStatus.query, unlocked: false, elapsed: 1))
        XCTAssertFalse(MacReplies.answerProgress(MacQueueStatus.query, unlocked: true, elapsed: 0.1))
        XCTAssertFalse(MacReplies.answerProgress(Data([1, 1]), unlocked: true, elapsed: 1))
        var wire = Data(repeating: 8, count: 16)
        XCTAssertNil(MacQueueStatus(reply: wire))
        let original = MacQueueStatus(bytes: 65537, sinceProgress: 0.5)
        original.append(to: &wire)
        XCTAssertEqual(wire.suffix(8), Data([0, 1, 0, 1, 0, 0, 1, 244]))
        XCTAssertEqual(MacQueueStatus(reply: wire), original)
        XCTAssertNil(MacQueueStatus(reply: wire + Data([0])))
        XCTAssertEqual(MacQueueStatus(bytes: 0, sinceProgress: 99).stalledMS, 0)
        XCTAssertEqual(MacQueueStatus(bytes: Int.max, sinceProgress: -1).pendingBytes, .max)
    }

    @MainActor
    func testReportDoesNotClaimDecodeOrCompositionLatency() throws {
        var r = StreamDiagnostics()
        XCTAssertTrue(DiagnosticPanel.lines(r)[7].contains("미지원"))
        var stats = RendererObservations()
        let report = try XCTUnwrap(RenderReport(
            previous: .init(frames: 0, dropped: 0, corrupt: 0, delay: 0),
            current: .init(frames: 10, dropped: 2, corrupt: 1, delay: 0.8)))
        stats.record(report, bytes: 73)
        r.renderer = stats
        let lines = DiagnosticPanel.lines(r)
        XCTAssertTrue(lines[7].contains("73 B"))
        XCTAssertTrue(lines[8].contains("폐기 2"))
        XCTAssertTrue(lines[9].contains("미상"))
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: r.encoded()) as? [String: Any])
        let renderer = try XCTUnwrap(data["renderer"] as? [String: Any])
        XCTAssertEqual(Set(renderer.keys), ["messages", "wireBytes", "latest"])
        let latest = try XCTUnwrap(renderer["latest"] as? [String: Any])
        XCTAssertEqual(Set(latest.keys), ["frames", "dropped", "corrupt", "delayMS"])
    }

    func testDisplayGapsAreNotSubmissions() {
        let meter = DiagnosticMonitor()
        func sample(_ frames: Int, _ dropped: Int, _ now: Double) {
            meter.observe(.init(frames: frames, dropped: dropped, corrupt: 0, delay: 0), at: now)
        }
        meter.admitted(1)
        meter.admitted(1.03)
        XCTAssertNil(meter.value.maxDisplayGapMS)
        sample(1, 0, 1)
        sample(2, 0, 1.1)
        sample(3, 1, 1.2)
        sample(4, 1, 1.6)
        XCTAssertEqual(meter.value.maxDisplayGapMS, 500)
        XCTAssertEqual(meter.value.maxSubmissionGapMS, 30)
        meter.report(.init(bytes: 512, sinceProgress: 0.01), at: 2)
        let value = meter.snapshot(at: 2.3, supported: true)
        XCTAssertEqual(value.sinceDisplayMS, 700)
        XCTAssertEqual(value.pendingBytes, 512)
        XCTAssertNil(meter.snapshot(at: 5.1, supported: true).pendingBytes)
        XCTAssertNil(meter.snapshot(at: 2.5, supported: false).pendingBytes)
        sample(0, 0, 6)
        XCTAssertNil(meter.snapshot(at: 6, supported: false).sinceDisplayMS)
    }

    @MainActor
    func testDiagnosticMenuRequiresVisibleSession() throws {
        _ = NSApplication.shared
        let menu = NSMenu()
        let remote = RemoteWindows()
        let layer = AVSampleBufferDisplayLayer()
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let session = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                    sink: VideoSink(renderer: layer.sampleBufferRenderer)) { _ in }
        remote.session = session
        defer { remote.clear(); session.stop() }
        var list = WindowList(macName: "Fake host", windows: [], active: .desktop)
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        let item = try XCTUnwrap(menu.item(withTitle: "연결 진단…"))
        XCTAssertTrue(item.target === remote)
        XCTAssertEqual(item.action, #selector(RemoteWindows.showDiagnostics))
        list.locked = true
        remote.update(list)
        remote.menuNeedsUpdate(menu)
        XCTAssertNil(menu.item(withTitle: "연결 진단…"))
    }

    @MainActor
    func testAllowlistedExportAndPanel() throws {
        _ = NSApplication.shared
        let panel = DiagnosticPanel()
        defer { panel.close() }
        var r = StreamDiagnostics()
        r.requestedWidth = 5120
        r.requestedHeight = 2880
        r.requestedColor = .c444Ten
        r.width = 3840
        r.height = 2160
        r.color = .c420
        r.maxSubmissionGapMS = 88
        r.maxDisplayGapMS = 300
        r.sinceDisplayMS = 100
        r.recovery = .reselect
        XCTAssertEqual(DiagnosticPanel.lines(r)[5], "Host 미지원")
        r.queueSupported = true
        r.pendingBytes = 8096
        r.noProgressMS = 120
        panel.update(r)
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNotNil(panel.report)
        let content = try XCTUnwrap(panel.contentView)
        let stack = try XCTUnwrap(content.subviews.compactMap { $0 as? NSStackView }.first)
        XCTAssertTrue(content.bounds.contains(stack.frame))
        if let file = ProcessInfo.processInfo.environment["SILL_TEST_DIAG_PANEL"] {
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let preview = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: preview))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.white.setFill()
            content.bounds.fill()
            rep.draw(in: content.bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            let png = try XCTUnwrap(preview.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: file), options: .withoutOverwriting)
        }
        let lines = DiagnosticPanel.lines(r)
        XCTAssertTrue(lines[0].contains("5120×2880") && lines[0].contains("3840×2160"))
        XCTAssertTrue(lines[1].contains("4:4:4") && lines[1].contains("4:2:0"))
        XCTAssertTrue(lines[5].contains("8096") && lines[6].contains("재선택"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try r.encoded().write(to: url, options: .atomic)
        let allowed = ["requestedWidth", "requestedHeight", "requestedColor", "width", "height",
                       "color", "maxSubmissionGapMS", "maxDisplayGapMS", "sinceDisplayMS",
                       "displayChanges", "admitted", "queueSupported", "pendingBytes", "noProgressMS", "recovery"]
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(allowed))
        XCTAssertEqual(Set(json.values.compactMap { $0 as? String }), ["444-10", "420-8", "reselect"])
        panel.update(nil)
        XCTAssertNil(panel.report)
    }
}
