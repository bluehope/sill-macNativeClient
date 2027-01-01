import AppKit
@testable import SillViewer
import AVFoundation
import VideoToolbox
import CoreImage
import Foundation
import StreamProtocol
import XCTest
@testable import MacViewerKit

// Use the actual CLI with its test-only loopback, fake input and software capture.
// The process owns its identity in a private temporary directory. No code is logged.
private final class Fixture {
    private let host: String
    private let directory: URL
    private var log = Pipe()
    private let group = NSCondition()
    private var output = ""
    private var process: Process?
    private(set) var port: UInt16 = 0
    private(set) var code = ""

    init(host: String) throws {
        self.host = host
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    private var lockState: URL { directory.appendingPathComponent("synthetic-lock") }

    func simulateLock(_ locked: Bool) throws {
        try (locked ? "1" : "0").write(to: lockState, atomically: true, encoding: .utf8)
    }

    func start(virtual: Bool = false, preconfigured: Bool = false, retina: Bool = false, still: Bool = false, board: String? = nil, audio: Bool = false, diagnostics: Bool = false,
               decoderDocument: Bool = false, twinDisplays: Bool = false, field: String? = nil, sandboxFiles: (inbox: URL, picked: URL)? = nil) throws {
        log.fileHandleForReading.readabilityHandler = nil
        log = Pipe()
        log.fileHandleForReading.readabilityHandler = { [weak self] pipe in
            let data = pipe.availableData
            guard let self, !data.isEmpty else { return }
            self.group.lock()
            let chunk = String(decoding: data, as: UTF8.self)
            self.output += chunk
            self.group.broadcast()
            self.group.unlock()
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: host)
        p.arguments = ["--synthetic", "--pairing", port == 0 ? "--remote" : "--remote=\(port)",
                       "--no-clipboard", "--no-files"]
        if preconfigured {
            p.arguments? += ["--virtual-desktop=device", "--virtual-desktop-only-while-shown", "--no-device-shortcuts"]
        }
        p.environment = ["PATH": "/usr/bin:/bin", "SILL_TEST_LOOPBACK": "1",
                         "SILL_TEST_SOFTWARE_ENCODER": "1", "SILL_TEST_NO_ROUTER": "1",
                         "SILL_TEST_NO_SCREEN": "1", "SILL_TEST_LOCK_IGNORE_MAC": "1",
                         "SILL_TEST_INPUT_LOG": "1", "SILL_TEST_REMOTE_DIR": directory.path]
        p.environment?["SILL_TEST_DISPLAYS"] = twinDisplays
            ? "First:480x300@1:60:0,0;Second:480x300@1:60:480,0"
            : "Fixture:480x300@1:60:0,0"
        if let field {
            p.environment?["SILL_TEST_FIELD"] = field
            p.environment?["SILL_TEST_INPUT_LOG"] = nil
        }
        if let files = sandboxFiles {
            p.arguments?.removeAll(where: { $0 == "--no-files" })
            p.environment?["SILL_TEST_FILES_DIR"] = files.inbox.path
            p.environment?["SILL_TEST_FILES_PICK"] = files.picked.path
        }
        if diagnostics {
            try simulateLock(false)
            p.environment?["SILL_TEST_LOCKED_FILE"] = lockState.path
            p.environment?["SILL_MAC_VIDEO_LAB"] = "1"
        }
        if audio {
            try simulateLock(false)
            p.environment?["SILL_TEST_LOCKED_FILE"] = lockState.path
            p.arguments?.append("--audio")
            if ProcessInfo.processInfo.environment["SILL_VIEWER_AV_CLOCK"] == "1" {
                p.environment?["SILL_TEST_AV_CLOCK"] = "1"
            }
        }
        if let board {
            p.arguments?.removeAll(where: { $0 == "--no-clipboard" })
            p.environment?["SILL_TEST_PASTEBOARD"] = board
            p.environment?["SILL_TEST_CLIPBOARD_ACCESS"] = "allowed"
        }
        if still { p.environment?["SILL_TEST_STILL_AFTER"] = "1" }
        if virtual {
            p.environment?["SILL_TEST_DISPLAYS"] = preconfigured ? "Fixture:1920x954@2:60:0,0" : "Fixture:960x800@1:60:0,0"
            if retina, ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HARDWARE"] == "1" {
                p.environment?.removeValue(forKey: "SILL_TEST_SOFTWARE_ENCODER")
                if decoderDocument || ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_COLORS"] == "1" {
                    p.environment?["SILL_LAB_ROWS"] = "1"
                    if ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_FEEDBACK"] == "1" {
                        p.environment?["SILL_LAB_METRICS"] = "1"
                    }
                    p.environment?["SILL_MAC_VIDEO_LAB"] = "1"
                }
            } else if retina { p.environment?["SILL_TEST_SOFTWARE_RETINA"] = "1" }
            p.environment?["SILL_TEST_VIRTUAL_DESKTOP"] = "1"
            p.environment?["SILL_TEST_STILL_AFTER"] = retina ? "18" : "0.8"
        }
        p.standardOutput = log
        p.standardError = log
        group.lock()
        output = ""
        group.unlock()
        process = p
        try p.run()
        let pattern = try NSRegularExpression(pattern: #"on port (\d+) .*Pair with ([0-9 ]+) or "#)
        let deadline = Date().addingTimeInterval(20)
        group.lock()
        defer { group.unlock() }
        while Date() < deadline {
            let text = output as NSString
            if let found = pattern.firstMatch(in: output, range: NSRange(location: 0, length: text.length)),
               let n = UInt16(text.substring(with: found.range(at: 1))) {
                code = text.substring(with: found.range(at: 2))
                port = n
                return
            }
            _ = group.wait(until: deadline)
        }
        throw FixtureError.noPort
    }

    func labSignal(_ value: String) throws {
        try value.write(to: directory.appendingPathComponent("signal"), atomically: true, encoding: .utf8)
    }

    func rendererReportBytes() -> [Int] {
        group.lock()
        defer { group.unlock() }
        return output.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("VideoLab renderer "), let value = line.split(separator: " ").last else { return nil }
            return Int(value)
        }
    }

    func reportCaptureTimes() {
        group.lock()
        defer { group.unlock() }
        for line in output.split(separator: "\n") where line.hasPrefix("AVSOURCE ") {
            let fields = line.split(separator: " ")
            if fields.count == 3, let stamp = Double(fields[1]), let capture = Double(fields[2]) {
                print("AVSOURCE", stamp, capture)
            }
        }
    }

    func fieldTrace() -> [String] {
        group.lock()
        defer { group.unlock() }
        return output.split(separator: "\n").filter { $0.hasPrefix("FIELD ") }.map(String.init)
    }

    func reportVideo() {
        group.lock()
        defer { group.unlock() }
        for line in output.split(separator: "\n") where
            line.hasPrefix("Synthetic capture:") || line.hasPrefix("Streaming a synthetic test pattern") ||
            line.hasPrefix("Encoder (software HEVC") || line.hasPrefix("Desktop:") {
            print("Fixture", line)
        }
    }

    // Only the CLI's synthetic input sink emits this marker. No real input or password is read.
    var syntheticSpaceEdges: [Bool] {
        group.lock()
        defer { group.unlock() }
        return output.split(separator: "\n").compactMap { line in
            if line.hasPrefix("Test input: key 49 down") { return true }
            if line.hasPrefix("Test input: key 49 up") { return false }
            return nil
        }
    }

    func receivedKey() -> Bool {
        group.lock()
        defer { group.unlock() }
        return output.contains("Test input: key 49 down") && output.contains("Test input: key 49 up")
    }

    enum FixtureError: Error { case noPort }

    func stop() {
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        process = nil
    }

    deinit {
        stop()
        log.fileHandleForReading.readabilityHandler = nil
        try? FileManager.default.removeItem(at: directory)
    }
}

// A headless display layer need not expose its current image. Decode the exact key
// sample also submitted to the renderer, without taking a screenshot of either Mac.
private final class KeyframeProbe {
    var inspectColor = false
    private(set) var decodedSets: ParameterSets?
    private(set) var pixelType: OSType = 0
    var decoded: ((CGSize, TimeInterval) -> Void)?
    private(set) var size = CGSize.zero

    func attach(_ sink: VideoSink) {
        sink.inspectKeyframe = { [weak self] sample in
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return }
            let sets = self?.inspectColor == true ? Self.parameterSets(format) : nil
            var session: VTDecompressionSession?
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                               imageBufferAttributes: nil, outputCallback: nil,
                                               decompressionSessionOut: &session) == noErr, let session else { return }
            defer { VTDecompressionSessionInvalidate(session) }
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                [weak self] status, _, pixel, _, _ in
                guard status == noErr, let pixel else { return }
                let pixelType = CVPixelBufferGetPixelFormatType(pixel)
                let size = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
                let at = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async {
                    self?.decodedSets = sets
                    self?.pixelType = pixelType
                    self?.size = size
                    self?.decoded?(size, at)
                }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
    }

    private static func parameterSets(_ format: CMFormatDescription) -> ParameterSets? {
        var result = [Data]()
        var count = 0, header: Int32 = 0
        repeat {
            var bytes: UnsafePointer<UInt8>?
            var length = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: result.count, parameterSetPointerOut: &bytes, parameterSetSizeOut: &length,
                    parameterSetCountOut: &count, nalUnitHeaderLengthOut: &header) == noErr, let bytes, count <= 16 else { return nil }
            result.append(Data(bytes: bytes, count: length))
        } while result.count < count
        return ParameterSets(nalUnitHeaderLength: Int(header), sets: result)
    }

    func clear() { size = .zero; decodedSets = nil }
}

final class StreamTests: XCTestCase {
    private func waitFor(_ label: String, timeout: TimeInterval = 20, condition: () -> Bool) throws {
        let finish = Date().addingTimeInterval(timeout)
        while Date() < finish {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("Timeout waiting for \(label)")
        throw TestError.timeout
    }

    enum TestError: Error { case timeout }

    // The synthetic host clamps capture to 1x and abandons slow software
    // encoders. Feed one 5K HEVC access unit separately to the same receiving path.
    @MainActor
    func testFiveKSample() throws {
        let sinkLayer = AVSampleBufferDisplayLayer()
        let sink = VideoSink(renderer: sinkLayer.sampleBufferRenderer)
        defer { withExtendedLifetime(sinkLayer) {} }
        let probe = KeyframeProbe()
        probe.attach(sink)
        let accessUnit = try fiveKSample()
        XCTAssertEqual(sink.configure(accessUnit.0.encoded()), CGSize(width: 5120, height: 2880))
        XCTAssertFalse(sink.submit(accessUnit.1, key: false))
        XCTAssertTrue(sink.submit(accessUnit.1, key: true))
        try waitFor("5K decode") { probe.size == CGSize(width: 5120, height: 2880) }
        XCTAssertFalse(sink.needsKeyframe)
        sink.reset()
        XCTAssertTrue(sink.needsKeyframe)
        print("Decoded independent HEVC sample 5120x2880")
    }

    #if DEBUG
    @MainActor
    func testDualDecodedPixelsAndLateKeyAfterResize() throws {
        // Real HEVC samples, no virtual monitor or window capture. Keep the
        // main 5K decoder alive throughout the side display transitions.
        let layers = (0..<2).map { _ in AVSampleBufferDisplayLayer() }
        defer { withExtendedLifetime(layers) {} }
        let sinks = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
        let probes = layers.map { _ in KeyframeProbe() }
        for (probe, sink) in zip(probes, sinks) { probe.attach(sink) }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sinks[0]) { _ in }
        func replay(_ kind: StreamMessageKind, _ bytes: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: true, payload: bytes)
            let head = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(head, bytes)
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        let stream = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false,
                                    virtualDesktop: true, virtualDesktopApps: false)
        let auth = HostSettingsState(settings: stream, persistent: false, virtualDisplayAvailable: true,
                                     softwareEncoder: true, sessionPaired: true)
        try replay(.hostSettings, Wire.encode(auth))
        try replay(.windowList, Wire.encode(list))
        let fiveK = CGSize(width: 5120, height: 2880)
        let fourK = CGSize(width: 3840, height: 2160)
        let a = try fiveKSample()
        let b = try hevcSample(width: 3840, height: 2160)
        let original = MacSurface(slot: 1, width: 5120, height: 2880)
        var side = MacSurface(slot: 1, width: 3840, height: 2160)
        let previous = SurfacePacket(key: side.key, config: a.0.encoded(), frame: a.1).encode()
        let current = SurfacePacket(key: side.key, config: b.0.encoded(), frame: b.1).encode()
        try replay(.parameterSets, a.0.encoded())
        try replay(.frame, a.1)
        viewer.attachDisplay(sinks[1], slot: 1)
        viewer.requestSurfaces([original])
        try replay(.macSurfaceFrame, previous)
        try waitFor("both initial 5K keyframes") { probes[0].size == fiveK && probes[1].size == fiveK }
        viewer.requestSurfaces([side])
        try replay(.macSurfaceFrame, current)
        try waitFor("independent 4K") { probes[1].size == fourK }
        XCTAssertFalse(sinks[1].needsKeyframe)
        probes[1].clear()
        try replay(.macSurfaceFrame, previous)
        XCTAssertFalse(sinks[1].needsKeyframe, "Late 5K key must not reset accepted 4K format")
        side.visible = false
        viewer.requestSurfaces([side])
        try replay(.macSurfaceFrame, current)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(probes[1].size, .zero)
        side.visible = true
        viewer.requestSurfaces([side])
        try replay(.macSurfaceFrame, current)
        try waitFor("4K after unhide") { probes[1].size == fourK }
        XCTAssertEqual(probes[0].size, fiveK)
        XCTAssertFalse(sinks[0].needsKeyframe)
        XCTAssertFalse(sinks[1].needsKeyframe)
        print("Mixed HEVC pixels primary=5120x2880 side=5120x2880->3840x2160 hidden=0 restored=3840x2160")
    }

    @MainActor
    func testInactiveWindowKeeps5KStreamAndIgnoresThumbnail() throws {
        // Offscreen AVSampleBufferDisplayLayer has no drawable. Decode the exact
        // access units for each sink independently and verify no reset on blur.
        let layers = (0..<3).map { _ in AVSampleBufferDisplayLayer() }
        defer { withExtendedLifetime(layers) {} }
        let sinks = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sinks[0]) {
            switch $0 {
            case .ready, .windowVideo, .color: break
            default: XCTFail("Catalog images must not reach a window renderer")
            }
        }
        let probes = layers.map { _ in KeyframeProbe() }
        for (probe, sink) in zip(probes, sinks) { probe.attach(sink) }
        viewer.attach(sinks[1], to: 1)
        viewer.attach(sinks[2], to: 2)
        let windows = [UInt32(1), 2].map {
            WindowInfo(id: $0, title: "Test", appName: "Test", bundleID: "test", width: 2560, height: 1440)
        }
        func replay(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        let unit = try fiveKSample()
        // Start from the default desktop and acknowledge each local focus
        // request before sending the untagged stream for that window.
        try replay(.windowList, Wire.encode(WindowList(macName: "Test", windows: windows, active: .desktop)))
        for id in 1...2 {
            viewer.select(.window(UInt32(id)))
            let list = WindowList(macName: "Test", windows: windows, active: .window(UInt32(id)))
            try replay(.windowList, Wire.encode(list))
            try replay(.parameterSets, unit.0.encoded())
            try replay(.frame, unit.1)
            try waitFor("decoded picture") {
                probes[id].size == CGSize(width: 5120, height: 2880)
            }
        }
        try replay(.thumbnail, ImageBlob.encodeThumbnail(windowID: 1, jpeg: Data([0xff, 0xd8, 0xff, 0xd9])))
        XCTAssertEqual(probes[1].size, CGSize(width: 5120, height: 2880))
        XCTAssertFalse(sinks[1].needsKeyframe)
        XCTAssertEqual(probes[0].size, .zero)
    }
    #endif

    @MainActor
    func testSimulatedVirtualDesktop() throws {
        let env = ProcessInfo.processInfo.environment
        let retina = env["SILL_VIEWER_TEST_RETINA"] == "1" && env["SILL_VIEWER_TEST_HARDWARE"] == "1"
        try checkDesktop(preconfigured: false, retina: retina)
    }

    @MainActor
    func testPreconfiguredDesktop() throws {
        try checkDesktop(preconfigured: true, retina: ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_RETINA"] == "1")
    }

    @MainActor
    private func checkDesktop(preconfigured: Bool, retina: Bool) throws {
        guard #available(macOS 14.4, *),
              let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires a local SillHost executable and macOS 14.4")
        }
        let fixture = try Fixture(host: path)
        try fixture.start(virtual: true, preconfigured: preconfigured, retina: retina)
        defer { fixture.stop(); fixture.reportVideo() }
        let layer = AVSampleBufferDisplayLayer()
        let probe = KeyframeProbe()
        layer.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
        defer { withExtendedLifetime(layer) {} }
        let renderer = layer.sampleBufferRenderer
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        var state: HostSettingsState?
        var current: WindowList?
        let hw = retina && ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HARDWARE"] == "1"
        var recoverySizes = [Double]()
        let colors = hw && ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_COLORS"] == "1"
        let prolonged = hw && preconfigured && ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_LONG"] == "1"
        var pairedCount = 0, retries = 0
        var received: StudioColor?
        var detail = false
        var size = CGSize.zero
        let sink = VideoSink(renderer: renderer)
        probe.attach(sink)
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: sink) { event in
            DispatchQueue.main.async {
                switch event {
                case .ready(let list): current = list
                case .paired: pairedCount += 1
                case .retrying:
                    retries += 1
                    state = nil
                    current = nil
                    received = nil
                    size = .zero
                    probe.clear()
                case .color(let mode): received = mode
                case .detail(_, let patch): if patch != nil { detail = true }
                case .settings(let s): state = s
                case .video(let w, let h, _, _): size = CGSize(width: w, height: h)
                    if prolonged, retries > 0, w == 5120, h == 2880, recoverySizes.isEmpty {
                        recoverySizes.append(ProcessInfo.processInfo.systemUptime)
                    }
                    print("Stream \(w)x\(h), decoded \(Int(probe.size.width))x\(Int(probe.size.height)), display \(current?.desktopDisplay ?? 0), virtual \(current?.desktopVirtual ?? 0)")
                default: break
                }
            }
        }
        defer { viewer.stop() }
        func request(_ mode: MacViewerKit.Picture.Size) -> Viewport {
            let panel = ViewportScreen(pixelWidth: 5120, pixelHeight: 2880, scale: 2, phone: false, hz: 60)
            return Picture.viewport(mode: mode, pixels: CGSize(width: 2400, height: 1664), screen: panel, fps: 30)
        }
        func checkSize(_ w: Int, _ h: Int) throws {
            try waitFor("decoded \(w)x\(h) pixels", timeout: 35) {
                size == CGSize(width: w, height: h) && probe.size == size && renderer.status == .rendering
            }
            print("Decoded test desktop \(w)x\(h)")
        }
        #if DEBUG
        var refs = 0, misses = 0, full = 0, receipts = 0, reports = 0
        if prolonged { viewer.testMedia(.pass) }
        let exerciseCache = colors && ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_FEEDBACK"] == "1"
        if exerciseCache {
            viewer.inspectFeedback = { kind, n in
                DispatchQueue.main.async {
                    switch kind {
                    case .macTextRef: refs += 1; XCTAssertEqual(n, 8)
                    case .macTextMiss: misses += 1
                    case .macText: full += 1; print("full patch bytes", n)
                    case .macReceipt: receipts += 1
                    case .macQoE: reports += 1
                    default: break
                    }
                }
            }
        }
        #endif
        if colors {
            viewer.measureFrames = true
            viewer.syntheticDocument = true
            if prolonged { viewer.color(.c444) }
            viewer.feedback(qoe: true, cache: true)
        }
        viewer.fit(request(.fit))
        viewer.start(code: fixture.code)
        try waitFor("paired host settings") { current?.active == .desktop && state?.sessionPaired == true }
        let scale = retina ? 2 : 1
        if !preconfigured { try checkSize(960, 800) }
        viewer.change(.retina(false))
        try waitFor("start on Standard") { state?.settings.captureScale == 1 }
        if preconfigured { try checkSize(1920, 954) }
        // Timestamp the independent decoder, before the periodic statistics
        // update. A timeout is a missing observation, never a 35 s decode.
        let targetSize = CGSize(width: 2560 * scale, height: 1440 * scale)
        let requestedAt = ProcessInfo.processInfo.systemUptime
        var firstDecode: Int?
        probe.decoded = { decoded, at in
            if decoded == targetSize, at >= requestedAt, firstDecode == nil {
                firstDecode = Int(1000 * (at - requestedAt))
            }
        }
        defer {
            let elapsed = firstDecode.map(String.init) ?? "missing"
            print("Virtual switch preset=\(preconfigured) hw=\(hw) width=\(2560 * scale) firstDecodeMs=\(elapsed)")
        }
        viewer.useRetinaDesktop(request(.fiveK))
        try waitFor("Retina and virtual display selected") {
            state?.settings.captureScale == 2 && current?.desktopVirtual != nil &&
                current?.desktopDisplay == current?.desktopVirtual
        }
        // An opt-in software Retina fixture can check the 2x buffers. Stock software caps at 1x.
        XCTAssertEqual(state?.softwareEncoder, !hw)
        try checkSize(2560 * scale, 1440 * scale)
        XCTAssertNotNil(firstDecode)
        XCTAssertEqual(state?.virtualDesktopState?.size, "2560x1440@2")
        #if DEBUG
        if prolonged {
            XCTAssertEqual(received, colors ? .c444 : .c420)
            // LabRows is stationary without a signal. A still image is not
            // a transport outage. Verify movement before withholding video.
            if colors { try fixture.labSignal("run-scroll") }
            let startFrames = viewer.mediaCounters.frames
            try waitFor("changing 5K picture before simulated loss", timeout: 5) {
                viewer.mediaCounters.frames >= startFrames + 10
            }
            func pulse() {
                viewer.input(.key(hidUsage: 0x2c, down: true, modifiers: 0))
                viewer.input(.key(hidUsage: 0x2c, down: false, modifiers: 0))
            }
            pulse()
            try waitFor("initial synthetic input", timeout: 3) { fixture.syntheticSpaceEdges == [true, false] }
            let before = viewer.mediaCounters
            let start = ProcessInfo.processInfo.systemUptime
            viewer.beginRecoveryTrace()
            viewer.testMedia(.silence)
            try waitFor("bounded retry across encoder generations", timeout: 15) { retries > 0 }
            let decision = ProcessInfo.processInfo.systemUptime
            let cut = viewer.mediaCounters
            pulse()  // disconnected, must be discarded
            try waitFor("paired again with frames still withheld", timeout: 10) {
                state?.sessionPaired == true && current?.active == .desktop &&
                    viewer.mediaCounters.filtered > cut.filtered
            }
            XCTAssertEqual(probe.size, .zero)
            let noPicture = viewer.mediaCounters
            pulse()  // metadata alone must not enable input
            let quiet = ProcessInfo.processInfo.environment["SILL_RECOVERY_QUIET"] == "1"
            if !quiet {
                try waitFor("traffic after blocked input", timeout: 4) {
                    viewer.mediaCounters.pongs > noPicture.pongs
                }
            }
            var decodeTimes = [(String, Double)]()
            probe.decoded = { dimensions, at in
                guard dimensions == targetSize, decodeTimes.isEmpty else { return }
                decodeTimes = [("decoded", at), ("callback", ProcessInfo.processInfo.systemUptime)]
            }
            let resumed = ProcessInfo.processInfo.systemUptime
            // No delta can prompt recovery in this control. Keep the first missed
            // key and drop only non-keys from here until the replacement arrives.
            print("RecoveryMode", quiet ? "keys-only" : "moving")
            viewer.testMedia(quiet ? .repair : .pass)
            let target = CGSize(width: 5120, height: 2880)
            try waitFor("fresh decoded virtual 5K after reconnect", timeout: 10) {
                state?.sessionPaired == true && current?.active == .desktop && current?.desktopVirtual != nil &&
                    current?.desktopDisplay == current?.desktopVirtual && probe.size == target &&
                    size == target && renderer.status == .rendering
            }
            let recovered = ProcessInfo.processInfo.systemUptime
            var timeline = viewer.recoveryTrace
            XCTAssertLessThan(timeline.count, 128)
            XCTAssertEqual(decodeTimes.count, 2)
            XCTAssertEqual(recoverySizes.count, 1)
            timeline += decodeTimes
            timeline += recoverySizes.map { ("size", $0) }
            timeline += [("decision", decision), ("checked", recovered)]
            for (event, at) in timeline.sorted(by: { $0.1 < $1.1 }) {
                print("RecoveryTrace", event, Int((at - start) * 1_000_000))
            }
            let expectedColor: StudioColor = colors ? .c444 : .c420
            XCTAssertEqual(received, expectedColor)
            print("ReconnectGate", expectedColor.rawValue, "withheldMs", Int((resumed - decision) * 1000),
                  "decodeAfterResumeMs", Int((recovered - resumed) * 1000))
            XCTAssertEqual(fixture.syntheticSpaceEdges, [true, false])
            pulse()
            try waitFor("first post-recovery synthetic input", timeout: 3) { fixture.syntheticSpaceEdges.count >= 4 }
            let inputMS = Int(1000 * (ProcessInfo.processInfo.systemUptime - recovered))
            RunLoop.current.run(until: Date().addingTimeInterval(1.2))
            XCTAssertEqual(fixture.syntheticSpaceEdges, [true, false, true, false])
            print("Synthetic input pre=2 during=0 after=2 observedMs=\(inputMS)")
            XCTAssertEqual(retries, 1)
            XCTAssertEqual(pairedCount, 1)
            XCTAssertGreaterThan(cut.filtered - before.filtered, 0)
            XCTAssertGreaterThan(cut.pongs - before.pongs, 1)
            XCTAssertGreaterThanOrEqual(decision - start, 7)
            // Progress replies can be just under two seconds apart. The
            // reselect still runs, but its redundant request may be coalesced.
            let sent = cut.requests - before.requests
            let limited = cut.rateLimited - before.rateLimited
            XCTAssertEqual(cut.repairRequests - before.repairRequests, 1)
            XCTAssertEqual(cut.reselections - before.reselections, 1)
            XCTAssertEqual(sent + limited, 2)
            XCTAssertTrue((1...2).contains(sent))
            if limited == 1 {
                XCTAssertGreaterThan(cut.limitedInterval, 0)
                XCTAssertLessThan(cut.limitedInterval, 2)
            }
            print("Recovery steps request=1 reselect=1 sent=\(sent) limited=\(limited) interval=\(cut.limitedInterval)")
            print("Long silence 5K restored retries=\(retries) pairs=\(pairedCount) keys=\(cut.requests-before.requests) filtered=\(cut.filtered-before.filtered) decisionMs=\(Int(1000 * (decision-start))) recoveredMs=\(Int(1000 * (recovered-decision)))")
            return
        }
        #endif
        if colors {
            for mode in StudioColor.allCases {
                if mode != .c420 { probe.clear(); received = nil }
                viewer.benchMode(mode, text: mode == .c444, ack: true, delay: 0)
                try waitFor("5K HEVC \(mode.rawValue)", timeout: 12) {
                    received == mode && probe.size == CGSize(width: 5120, height: 2880)
                }
                XCTAssertEqual(state?.softwareEncoder, false)
                print("5K mode decoded", mode.rawValue)
                if mode == .c444 {
                    try waitFor("settled text patch", timeout: 5) { detail }
                    print("5K settled detail received")
                    #if DEBUG
                    if exerciseCache {
                        try fixture.labSignal("idle-duplicate")
                        try waitFor("cached patch reference", timeout: 4) { refs > 0 }
                        viewer.evictTestRegion()
                        let old = full
                        try fixture.labSignal("idle-evicted")
                        try waitFor("missing reference repaired", timeout: 4) { misses > 0 && full > old }
                        XCTAssertEqual(misses, 1)
                        try fixture.labSignal("run-scroll")
                        let start = Date()
                        try waitFor("scrolling receipts", timeout: 5) { receipts > 10 && Date().timeIntervalSince(start) >= 3 }
                        try fixture.labSignal("idle-end")
                        print("Feedback refs=\(refs) misses=\(misses) full=\(full) receipts=\(receipts) qoe=\(reports)")
                        if ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_LEGACY_QOE"] == "1" {
                            XCTAssertNil(current?.macQoEObservation)
                            XCTAssertEqual(reports, 0)
                        } else {
                            XCTAssertEqual(current?.macQoEObservation, true)
                            XCTAssertGreaterThan(reports, 0)
                            try waitFor("matched renderer reports", timeout: 4) {
                                fixture.rendererReportBytes().count == reports
                            }
                            let sizes = fixture.rendererReportBytes()
                            XCTAssertTrue(sizes.allSatisfy { (15...526).contains($0) })
                            print("Observed renderer reports=\(sizes.count) wireBytes=\(sizes.reduce(0, +))")
                        }
                        viewer.feedback(qoe: false, cache: true)
                        try fixture.labSignal("run-no-reports")
                        let previousReports = reports, previousReceipts = receipts
                        let disabled = Date()
                        try waitFor("ACK without QoE", timeout: 6) {
                            receipts > previousReceipts + 5 && Date().timeIntervalSince(disabled) >= 2.2
                        }
                        XCTAssertEqual(reports, previousReports)
                        try fixture.labSignal("idle-no-reports")
                    }
                    #endif
                }
            }
            return
        }
        #if DEBUG
        if preconfigured && !retina {
            XCTAssertEqual(current?.macStreamPriority, true)
            viewer.setMotion(true)
            viewer.simulateBacklog()
            try checkSize(1280, 720)
            XCTAssertEqual(state?.virtualDesktopState?.size, "2560x1440@2")
            viewer.setMotion(false)
            viewer.simulateBacklog()
            try checkSize(2560, 1440)
            XCTAssertEqual(state?.virtualDesktopState?.size, "2560x1440@2")
        }
        #endif
        viewer.fit(request(.uhd))
        try checkSize(1920 * scale, 1080 * scale)
        XCTAssertEqual(state?.virtualDesktopState?.size, "1920x1080@2")
        viewer.fit(request(.fit))
        try checkSize(1200 * scale, 832 * scale)
        XCTAssertEqual(state?.virtualDesktopState?.size, "1200x832@2")
        viewer.nextDisplay()
        if preconfigured { try checkSize(1920 * scale, 954 * scale) }
        else { try checkSize(960, 800) }
        viewer.change(.virtualDesktop(false))
        try waitFor("virtual desktop disabled") { state?.settings.virtualDesktop == false }
    }

    #if DEBUG
    // At the boundary between wire parsing and decode. Only the fixture advances
    // its private counter for filtered packets, never the recovery policy.
    @MainActor
    func testHealthyControlWithSilentVideo() throws {
        guard #available(macOS 14.4, *),
              let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Provide the local synthetic test host")
        }
        for still in [true, false] {
            let fixture = try Fixture(host: path)
            try fixture.start(still: still)
            defer { fixture.stop() }
            let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
            let layer = AVSampleBufferDisplayLayer()
            layer.frame = CGRect(x: 0, y: 0, width: 480, height: 300)
            defer { withExtendedLifetime(layer) {} }
            let sink = VideoSink(renderer: layer.sampleBufferRenderer)
            let probe = KeyframeProbe()
            probe.attach(sink)
            var retries = 0, ended = false
            let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { event in
                DispatchQueue.main.async {
                    switch event {
                    case .retrying: retries += 1
                    case .ended: ended = true
                    default: break
                    }
                }
            }
            viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
            viewer.testMedia(.pass)
            viewer.start(code: fixture.code)
            defer { viewer.stop() }
            try waitFor("paired loopback video") { probe.size.width > 0 && viewer.mediaCounters.frames > 0 }
            if still {
                // Let synthetic capture reach its still period and flush the final frame.
                RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            } else {
                let previous = viewer.mediaCounters
                viewer.testMedia(.delay)
                try waitFor("delayed frames and control replies") {
                    let current = viewer.mediaCounters
                    return current.frames >= previous.frames + 5 && current.delayed >= 5 && current.pongs > previous.pongs
                }
                print("Media probe delay35ms frames", viewer.mediaCounters.delayed, "retries", retries)
                viewer.testMedia(.silence)
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            }
            let start = viewer.mediaCounters
            RunLoop.current.run(until: Date().addingTimeInterval(3.25))
            let end = viewer.mediaCounters
            print("Media probe", still ? "still" : "filtered", "pongs", end.pongs-start.pongs,
                  "admitted", end.frames-start.frames, "filtered", end.filtered-start.filtered,
                  "keyRequests", end.requests-start.requests, "retries", retries)
            XCTAssertGreaterThan(end.pongs, start.pongs)
            XCTAssertEqual(end.frames, start.frames)
            XCTAssertEqual(retries, 0)
            XCTAssertFalse(ended)
            if still {
                XCTAssertEqual(end.requests, start.requests)
                XCTAssertEqual(end.filtered, start.filtered)
            } else {
                XCTAssertGreaterThan(end.filtered, start.filtered)
                XCTAssertGreaterThan(end.requests, start.requests)
                XCTAssertLessThanOrEqual(end.requests - start.requests, 2)
                // Do not feed a broken prediction chain back into the renderer.
                // A missing video recovery test ends with a fresh keyframe.
                let began = ProcessInfo.processInfo.systemUptime
                probe.clear()
                viewer.testMedia(.repair)
                try waitFor("fresh reference after automatic repair") {
                    probe.size.width > 0 && viewer.mediaCounters.frames > end.frames
                }
                print("Media probe automatic repair to decoded key ms",
                      Int((ProcessInfo.processInfo.systemUptime - began) * 1000))
                XCTAssertEqual(retries, 0)
            }
        }
    }
    #endif

    func testSpecificDecoderErrorsOnly() {
        let vt = NSError(domain: NSOSStatusErrorDomain, code: Int(kVTVideoDecoderUnsupportedDataFormatErr))
        let wrapper = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue,
                              userInfo: [NSUnderlyingErrorKey: vt])
        XCTAssertTrue(DecoderFailure.isUnsupported(wrapper))
        XCTAssertTrue(DecoderFailure.isUnsupported(vt))
        XCTAssertFalse(DecoderFailure.isUnsupported(nil))
        XCTAssertFalse(DecoderFailure.isUnsupported(NSError(domain: "Other", code: vt.code)))
        for code in [AVError.Code.formatUnsupported, .decoderNotFound, .decodeFailed, .decoderTemporarilyUnavailable] {
            let error = NSError(domain: AVFoundationErrorDomain, code: code.rawValue)
            XCTAssertEqual(DecoderFailure.isUnsupported(error), code == .formatUnsupported || code == .decoderNotFound)
        }
        XCTAssertFalse(DecoderFailure.isUnsupported(NSError(domain: NSOSStatusErrorDomain, code: Int(kVTVideoDecoderBadDataErr))))
    }

    @MainActor
    func testDecoderFallbackMenuAndRetry() throws {
        _ = NSApplication.shared
        let remote = RemoteWindows()
        defer { remote.clear() }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macVideoLab = 1
        remote.update(list)
        let menu = NSMenu()
        remote.receive(.decoderFallback(.c444))
        remote.received = .c420
        remote.menuNeedsUpdate(menu)
        let reason = try XCTUnwrap(menu.items.first { $0.title.contains("디코딩 미지원") })
        XCTAssertTrue(reason.title.contains(StudioColor.c444.label))
        XCTAssertTrue(reason.title.contains("수신 " + StudioColor.c420.label))
        XCTAssertFalse(reason.isEnabled)
        let settings = try XCTUnwrap(menu.item(withTitle: "고급 전송 설정")?.submenu)
        XCTAssertEqual(settings.item(withTitle: "Progressive Text · 4:4:4 8-bit")?.isEnabled, false)
        XCTAssertTrue(settings.items.first?.title.hasPrefix("HEVC 요청 · 4:2:0") == true)
        let item = try XCTUnwrap(menu.item(withTitle: "HEVC 색상")?.submenu?.item(withTitle: StudioColor.c444.label))
        XCTAssertEqual(item.state, .on)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        remote.menuNeedsUpdate(menu)
        XCTAssertFalse(menu.items.contains { $0.title.contains("디코딩 미지원") })
    }

    #if DEBUG
    @MainActor
    private func checkSideDecoder(_ sets: ParameterSets, address: Destination) throws {
        let main = AVSampleBufferDisplayLayer()
        let side = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime((main, side)) {} }
        let secondary = VideoSink(renderer: side.sampleBufferRenderer)
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: main.sampleBufferRenderer)) { _ in }
        var events = [StudioColor?]()
        viewer.configureServices(sound: false) { if case .decoderFallback(let mode) = $0 { events.append(mode) } }
        viewer.color(.c444)
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 800, height: 600), screen: nil, fps: 30))
        func deliver(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: false, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.macSurfaces = true
        list.macVideoLab = 1
        try deliver(.windowList, Wire.encode(list))
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false, virtualDesktop: true, virtualDesktopApps: false)
        let settings = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                         softwareEncoder: false, sessionPaired: true)
        try deliver(.hostSettings, Wire.encode(settings))
        viewer.attachDisplay(secondary, slot: 1)
        let extra = MacSurface(slot: 1, width: 3840, height: 2160)
        viewer.requestSurfaces([extra])
        XCTAssertEqual(viewer.replaySurfaces, [extra])
        func reject() {
            let error = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decoderNotFound.rawValue)
            NotificationCenter.default.post(name: AVSampleBufferVideoRenderer.didFailToDecodeNotification,
                object: side.sampleBufferRenderer, userInfo: [AVSampleBufferVideoRenderer.didFailToDecodeNotificationErrorKey: error])
        }
        XCTAssertNotNil(secondary.configure(sets.encoded()))
        reject()
        secondary.endPresentation()
        viewer.replayDecoderCheck()
        XCTAssertTrue(events.isEmpty)
        XCTAssertNotNil(secondary.configure(sets.encoded()))
        reject()
        viewer.replayDecoderCheck()
        viewer.replayDecoderCheck()
        XCTAssertEqual(events, [.c444])
        viewer.replayDisconnect()
        XCTAssertEqual(events, [.c444, nil])
    }

    #endif
    @MainActor
    func testDecoderFallbackOnHardwareLoopback() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["SILL_VIEWER_TEST_HOST"], env["SILL_VIEWER_TEST_HARDWARE"] == "1",
              env["SILL_TEST_DECODER_FALLBACK"] == "1" else {
            throw XCTSkip("Requires hardware HEVC and the synthetic document Host")
        }
        let fixture = try Fixture(host: host)
        try fixture.start(virtual: true, preconfigured: true, retina: true, decoderDocument: true)
        defer { fixture.stop() }
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
        defer { withExtendedLifetime(layer) {} }
        let renderer = layer.sampleBufferRenderer
        let sink = VideoSink(renderer: renderer)
        let probe = KeyframeProbe()
        probe.attach(sink)
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        var received: StudioColor?
        probe.inspectColor = true
        var rejected = [StudioColor]()
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { event in
            if case .color(let c) = event { DispatchQueue.main.async { received = c } }
        }
        viewer.measureFrames = true
        viewer.syntheticDocument = true
        viewer.configureServices(sound: false) { event in
            if case .decoderFallback(let c?) = event { DispatchQueue.main.async { rejected.append(c) } }
        }
        defer { viewer.stop() }
        viewer.fit(Picture.viewport(mode: .fit, pixels: layer.frame.size, screen: nil, fps: 30))
        viewer.color(.c444)
        viewer.start(code: fixture.code)
        func signal(_ code: AVError.Code, to target: AVSampleBufferVideoRenderer) {
            let error = NSError(domain: AVFoundationErrorDomain, code: code.rawValue)
            NotificationCenter.default.post(name: AVSampleBufferVideoRenderer.didFailToDecodeNotification,
                object: target, userInfo: [AVSampleBufferVideoRenderer.didFailToDecodeNotificationErrorKey: error])
        }
        func see(_ mode: StudioColor) throws {
            try waitFor("decoded " + mode.rawValue, timeout: 8) {
                received == mode && probe.decodedSets.flatMap(StudioColor.inspect) == mode && renderer.status == .rendering
            }
        }
        let other = AVSampleBufferDisplayLayer()
        for (index, mode) in [StudioColor.c444, .c422, .c444Ten].enumerated() {
            if index > 0 { probe.clear(); viewer.color(mode) }
            try see(mode)
            #if DEBUG
            if index == 0 {
                try checkSideDecoder(try XCTUnwrap(probe.decodedSets), address: address)
            }
            #endif
            signal(.formatUnsupported, to: other.sampleBufferRenderer)
            signal(.decodeFailed, to: renderer)
            signal(.decoderTemporarilyUnavailable, to: renderer)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            XCTAssertEqual(rejected.count, index)
            XCTAssertEqual(received, mode)
            probe.clear()
            let injected = ProcessInfo.processInfo.systemUptime
            signal(.formatUnsupported, to: renderer)
            signal(.formatUnsupported, to: renderer)
            try see(.c420)
            let fallbackMs = Int((ProcessInfo.processInfo.systemUptime - injected) * 1000)
            XCTAssertEqual(rejected.count, index + 1)
            XCTAssertEqual(rejected.last, mode)
            let pixel = probe.pixelType
            XCTAssertTrue([kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                           kCVPixelFormatType_420YpCbCr8BiPlanarFullRange].contains(pixel))
            signal(.formatUnsupported, to: renderer)
            viewer.setMotion(true)
            viewer.setMotion(false)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            XCTAssertEqual(received, .c420)
            XCTAssertEqual(rejected.count, index + 1)
            probe.clear()
            viewer.color(mode)
            try see(mode)
            print("DECODER requested=\(mode.rawValue) fallback=420-8 pixel=\(pixel) transitions=1 manual=\(mode.rawValue) observedMs=\(fallbackMs)")
        }
    }

    @MainActor
    func testColorCompatibility() throws {
        guard #available(macOS 14.4, *),
              let host = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Set SILL_VIEWER_TEST_HOST for loopback color checks")
        }
        _ = NSApplication.shared
        let legacy = ProcessInfo.processInfo.environment["SILL_VIEWER_LEGACY_HOST"]
        for capable in [false, true] {
            let fixture = try Fixture(host: capable ? host : (legacy ?? host))
            try fixture.start(diagnostics: capable)
            defer { fixture.stop() }
            let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
            let remote = RemoteWindows()
            let layer = AVSampleBufferDisplayLayer()
            layer.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
            defer { withExtendedLifetime(layer) {} }
            let sink = VideoSink(renderer: layer.sampleBufferRenderer)
            let probe = KeyframeProbe()
            probe.attach(sink)
            var advertised: Bool?
            let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { event in
                DispatchQueue.main.async {
                    switch event {
                    case .ready(let list):
                        advertised = list.macVideoLab == 1
                        remote.update(list)
                    case .color(let color): remote.received = color
                    default: break
                    }
                }
            }
            remote.session = viewer
            defer { viewer.stop(); remote.clear() }
            viewer.fit(Picture.viewport(mode: .fit, pixels: layer.frame.size, screen: nil, fps: 30))
            viewer.start(code: fixture.code)
            try waitFor("decode on 420 host") {
                advertised != nil && remote.received == .c420 && probe.size.width > 0 &&
                layer.sampleBufferRenderer.status == .rendering
            }
            XCTAssertEqual(advertised, capable)
            let menu = NSMenu()
            remote.menuNeedsUpdate(menu)
            let line = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("HEVC 수신") })
            XCTAssertFalse(line.isEnabled)
            XCTAssertTrue(line.title.contains(StudioColor.c420.label))
            XCTAssertEqual(menu.item(withTitle: "HEVC 색상") != nil, capable)
            XCTAssertTrue(line.title.contains(capable ? "요청 4:4:4" : "색상 선택 미지원"))
            print("COLOR advertised=\(capable) received=420-8 menu=\(capable) decoded=true")
        }
    }

    @MainActor
    func testEqualSizeDesktopStopsUseFreshRenderers() throws {
        guard #available(macOS 14.4, *),
              let host = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires a synthetic SillHost on macOS 14.4 or later")
        }
        let fixture = try Fixture(host: host)
        try fixture.start(twinDisplays: true)
        defer { fixture.stop() }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        let picture = PictureView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        let sink = picture.desktopSink()
        let probe = KeyframeProbe()
        probe.attach(sink)
        var pairs = 0, retries = 0
        var current: Int?
        let client = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { event in
            DispatchQueue.main.async {
                switch event {
                case .paired: pairs += 1
                case .retrying: retries += 1
                case .ready(let list) where list.active == .desktop: current = list.desktopDisplay
                default: break
                }
            }
        }
        defer { client.stop() }
        client.fit(Picture.viewport(mode: .fit, pixels: picture.bounds.size, screen: nil, fps: 30))
        client.start(code: fixture.code)
        var previous: AVSampleBufferDisplayLayer?
        for stop in [1, 2, 1] {
            if previous != nil {
                probe.clear()
                client.nextDisplay()
            }
            try waitFor("a fresh displayed frame on desktop \(stop)") {
                current == stop && picture.video !== previous &&
                    picture.video.sampleBufferRenderer.status == .rendering && probe.size != .zero
            }
            XCTAssertEqual(probe.size, picture.bounds.size)
            previous = picture.video
            print("DesktopCycle stop=\(stop) decoded=\(Int(probe.size.width))x\(Int(probe.size.height))")
        }
        client.input(.key(hidUsage: 0x2c, down: true, modifiers: 0))
        client.input(.key(hidUsage: 0x2c, down: false, modifiers: 0))
        try waitFor("dry-run input after returning to the first display") { fixture.receivedKey() }
        XCTAssertEqual(pairs, 1)
        XCTAssertEqual(retries, 0)
    }

    @MainActor
    func testRealHost() throws {
        guard #available(macOS 14.4, *),
              let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Set SILL_VIEWER_TEST_HOST to the absolute path of a built SillHost on macOS 14.4 or newer")
        }
        let fixture = try Fixture(host: path)
        try fixture.start()
        defer { fixture.stop() }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        let store = PairingStore(memoryOnly: true)
        let layer = AVSampleBufferDisplayLayer()
        let probe = KeyframeProbe()
        layer.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
        defer { withExtendedLifetime(layer) {} }
        let renderer = layer.sampleBufferRenderer
        var paired = 0, retries = 0, ended = 0
        var active = false
        var frameSize = CGSize.zero
        var rate = 0
        func connect(_ digits: String) -> ViewerSession {
            let sink = VideoSink(renderer: renderer)
            probe.attach(sink)
            let client = ViewerSession(address: address, store: store, sink: sink) { event in
                DispatchQueue.main.async {
                    switch event {
                    case .paired: paired += 1
                    case .connecting, .detail, .color, .settings, .desktopNotice, .windowVideo, .dragFile: break
                    case .retrying: retries += 1; active = false
                    case .ready(let list): active = list.active == .desktop
                    case .video(let width, let height, let fps, _):
                        frameSize = CGSize(width: width, height: height)
                        rate = fps
                    case .ended(let reason):
                        print("Viewer closed: \(reason)")
                        ended += 1
                    }
                }
            }
            client.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 1280, height: 800),
                                        screen: nil, fps: 30))
            client.start(code: digits)
            return client
        }
        func verifyPicture() throws {
            try waitFor("a desktop frame") {
                active && rate > 0 && frameSize == probe.size && probe.size.width > 0 && renderer.status == .rendering
            }
            probe.clear()
            print("Decoded \(Int(frameSize.width))x\(Int(frameSize.height)) · received \(rate) fps")
        }
        let first = connect(fixture.code)
        defer { first.stop() }
        try waitFor("mutual pairing proof") { paired == 1 }
        try verifyPicture()
        XCTAssertEqual(retries, 0)
        first.input(.key(hidUsage: 0x2c, down: true, modifiers: 0))
        first.input(.key(hidUsage: 0x2c, down: false, modifiers: 0))
        try waitFor("dry-run key down and up") { fixture.receivedKey() }
        fixture.stop()
        try waitFor("retry after transport loss") { retries > 0 }
        print("Media probe socket loss retries", retries)
        rate = 0
        try fixture.start()
        try verifyPicture()
        XCTAssertEqual(paired, 1)
        first.stop()
        try waitFor("clean shutdown") { ended == 1 }
        active = false
        rate = 0
        let saved = connect("")
        defer { saved.stop() }
        try verifyPicture()
        XCTAssertEqual(paired, 1)
        saved.stop()
        try waitFor("second shutdown") { ended == 2 }
        let record = try XCTUnwrap(store.read(address))
        try store.save(PairingRecord(deviceKey: record.deviceKey, hostPin: Data(repeating: 0, count: 32)), for: address)
        active = false
        let refused = connect("")
        defer { refused.stop() }
        try waitFor("mismatching host refused") { ended == 3 }
        XCTAssertFalse(active)
        XCTAssertEqual(paired, 1)
    }
}

extension StreamTests {
    @MainActor
    func testPairedPrivatePasteboards() throws {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires the local SillHost CLI")
        }
        let host = NSPasteboard.withUniqueName()
        let local = NSPasteboard.withUniqueName()
        defer { host.releaseGlobally(); local.releaseGlobally() }
        let fixture = try Fixture(host: path)
        try fixture.start(still: true, board: host.name.rawValue)
        defer { fixture.stop() }
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        var paired = false, generation = 0
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { event in
            DispatchQueue.main.async {
                if case .ready(let list) = event { generation = list.clipboard ?? 0 }
                if case .settings(let state) = event { paired = state.sessionPaired == true }
            }
        }
        let copies = ViewerClipboard(board: local, canRead: { true })
        var receipts = 0
        viewer.configureServices(sound: false) { service in
            DispatchQueue.main.async {
                switch service {
                case .clipboard(let text): copies.receive(text: text)
                case .clipboardImage(let image): copies.receive(image: image)
                default: return
                }
                receipts += 1
            }
        }
        defer { copies.reset(); viewer.stop() }
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
        viewer.start(code: fixture.code)
        try waitFor("paired image clipboard") { paired && generation >= 2 }
        func settle(_ seconds: Double = 0.8) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        func text(_ board: NSPasteboard, _ value: String) {
            board.clearContents()
            XCTAssertTrue(board.setString(value, forType: .string))
        }
        text(host, "before-host")
        text(local, "before-local")
        copies.set(viewer, send: true, receive: true, images: false)
        settle()
        XCTAssertEqual(host.string(forType: .string), "before-host")
        XCTAssertEqual(local.string(forType: .string), "before-local")
        text(local, "Viewer → Studio")
        copies.poll()
        try waitFor("viewer text", timeout: 4) { host.string(forType: .string) == "Viewer → Studio" }
        text(host, "Studio → Viewer")
        let count = host.changeCount
        try waitFor("host text", timeout: 4) { local.string(forType: .string) == "Studio → Viewer" }
        settle()
        XCTAssertEqual(host.changeCount, count)
        XCTAssertEqual(receipts, 1)
        func image(_ byte: UInt8) throws -> Data {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 8,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 48, bitsPerPixel: 32))
            memset(bitmap.bitmapData, Int32(byte), 48 * 8)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let a = try image(255), b = try image(120)
        host.clearContents()
        host.setData(a, forType: .png)
        settle()
        XCTAssertEqual(receipts, 1)
        copies.set(viewer, send: false, receive: false, images: true)
        settle()
        text(host, "image-only")
        settle()
        XCTAssertEqual(receipts, 1)
        local.clearContents()
        local.setData(b, forType: .png)
        copies.poll()
        try waitFor("viewer PNG", timeout: 5) { host.data(forType: .png) == b }
        host.clearContents()
        host.setData(a, forType: .png)
        let afterImage = host.changeCount
        try waitFor("host PNG", timeout: 5) { local.data(forType: .png) == a }
        settle()
        XCTAssertEqual(host.changeCount, afterImage)
        XCTAssertEqual(receipts, 2)
        copies.set(viewer, send: false, receive: false, images: false)
        settle(0.4)
        text(host, "unsubscribed")
        settle()
        XCTAssertEqual(receipts, 2)
        XCTAssertEqual(local.data(forType: .png), a)
        print("Private boards: text both ways, images both ways, no initial copy, echo or disabled delivery")
    }
}

#if DEBUG
extension StreamTests {
    @MainActor
    func testOfflineAudioOnReconnect() throws {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires a local synthetic host")
        }
        let fixture = try Fixture(host: path)
        try fixture.start(audio: true)
        defer { fixture.stop() }
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        var retries = 0
        var locked = false
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { event in
            if case .ready(let list) = event { DispatchQueue.main.async { locked = list.locked == true } }
            if case .retrying = event { DispatchQueue.main.async { retries += 1 } }
        }
        let trace = ProcessInfo.processInfo.environment["SILL_VIEWER_AV_CLOCK"] == "1"
        let replay = ProcessInfo.processInfo.environment["SILL_VIEWER_AV_REPLAY"] == "1"
        viewer.useOfflineAudio(trace: trace, replay: replay)
        var startAudio = 0, startVideo = 0
        var generations = Set<Int>()
        func measure(_ phase: String) throws {
            guard trace else { return }
            try waitFor("sustained audio and video in " + phase, timeout: 8) {
                (viewer.offlineAudio?.renders.count ?? 0) >= startAudio + 320 &&
                    viewer.offlinePictures.count >= startVideo + 15
            }
            let counts = try XCTUnwrap(viewer.offlineAudio)
            let audio = counts.renders.dropFirst(startAudio)
            let video = viewer.offlinePictures.dropFirst(startVideo)
            let first = try XCTUnwrap(audio.first)
            XCTAssertTrue(generations.insert(first.generation).inserted)
            XCTAssertTrue(audio.allSatisfy { $0.generation == first.generation && $0.epoch == first.epoch })
            XCTAssertEqual(Set(audio.map { $0.sequence }).count, audio.count)
            XCTAssertEqual(counts.packets, counts.renders.count)
            for render in audio {
                print("AVPCM", phase, render.generation, render.epoch, render.sequence,
                      render.source, render.mixed, render.frames)
            }
            for (stamp, time) in video { print("AVVIDEO", phase, stamp, time) }
        }
        viewer.configureServices(sound: true) { _ in }
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
        viewer.start(code: fixture.code)
        defer {
            if let counts = viewer.offlineAudio {
                print("Offline audio formats=\(counts.formats) packets=\(counts.packets) frames=\(counts.frames) errors=\(counts.errors)")
            }
            viewer.stop()
        }
        try waitFor("decoded AAC-ELD through offline mixer", timeout: 8) { (viewer.offlineAudio?.packets ?? 0) >= 25 }
        try measure("initial")
        fixture.stop()
        if trace { fixture.reportCaptureTimes() }
        try waitFor("retry after host exit") { retries > 0 }
        let stopped = try XCTUnwrap(viewer.offlineAudio)
        startAudio = stopped.renders.count
        startVideo = viewer.offlinePictures.count
        try fixture.start(audio: true)
        try waitFor("audio after pinned reconnect", timeout: 10) {
            guard let counts = viewer.offlineAudio else { return false }
            return counts.formats > stopped.formats && counts.packets >= stopped.packets + 25
        }
        try measure("rejoined")
        try fixture.simulateLock(true)
        try waitFor("synthetic lock") { locked }
        let atLock = try XCTUnwrap(viewer.offlineAudio)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(viewer.offlineAudio?.frames, atLock.frames)
        let leaked = (viewer.offlineAudio?.frames ?? -1) - atLock.frames
        startAudio = atLock.renders.count
        startVideo = viewer.offlinePictures.count
        try fixture.simulateLock(false)
        try waitFor("audio resumes after unlock", timeout: 8) {
            !locked && (viewer.offlineAudio?.frames ?? 0) > atLock.frames
        }
        try measure("unlocked")
        viewer.muteSound()
        let muted = try XCTUnwrap(viewer.offlineAudio)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(viewer.offlineAudio?.frames, muted.frames)
        XCTAssertEqual(viewer.offlineAudio?.errors, 0)
        XCTAssertGreaterThan(muted.frames, 20_000)
        if trace {
            fixture.reportCaptureTimes()
            let duplicates = viewer.injectedDuplicates
            if replay { XCTAssertGreaterThanOrEqual(duplicates, muted.packets) }
            else { XCTAssertEqual(duplicates, 0) }
            XCTAssertEqual(muted.renders.count, muted.packets)
            XCTAssertEqual(muted.formats, 3)
            for (previous, next) in zip(muted.renders, muted.renders.dropFirst()) {
                XCTAssertGreaterThan(next.source, previous.source)
                if next.generation == previous.generation {
                    XCTAssertGreaterThan(Int32(bitPattern: next.sequence &- previous.sequence), 0)
                }
            }
            print("AVREPLAY", duplicates, muted.packets)
            print("AVGATES", generations.count, leaked,
                  (viewer.offlineAudio?.frames ?? -1) - muted.frames, muted.errors)
        }
    }
}
#endif

extension StreamTests {
    /// Exercise both real transfer state machines on a paired loopback socket.
    /// The synthetic Host owns a private inbox and never opens a user panel.
    @MainActor
    func testPairedFileRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires the local SillHost CLI")
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let hostFolder = root.appendingPathComponent("studio")
        let localFolder = root.appendingPathComponent("viewer")
        for url in [hostFolder, localFolder] {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
        }
        let inbound = hostFolder.appendingPathComponent("sample.txt")
        let outbound = root.appendingPathComponent(inbound.lastPathComponent)
        let bytes = Data((0..<301_103).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: outbound)
        let host = try Fixture(host: path)
        try host.start(still: true, sandboxFiles: (hostFolder, inbound))
        defer { host.stop() }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(host.port)))
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        let probe = KeyframeProbe()
        probe.attach(sink)
        var ready = false, paired = false
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: sink) { event in
            DispatchQueue.main.async {
                if case .ready(let list) = event {
                    ready = list.active == .desktop && (list.files ?? 0) >= FilePolicy.gives
                    XCTAssertNotEqual(list.macFileDrag, true)
                }
                if case .settings(let state) = event { paired = state.sessionPaired == true }
            }
        }
        defer { viewer.stop() }
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
        viewer.start(code: host.code)
        try waitFor("paired file support") { paired && ready && probe.size.width > 0 }
        viewer.drop([outbound], point: nil, source: .desktop)
        try waitFor("confirmed upload", timeout: 8) { (try? Data(contentsOf: inbound)) == bytes }
        viewer.pickFiles(into: localFolder)
        let copy = localFolder.appendingPathComponent(inbound.lastPathComponent)
        try waitFor("requested download", timeout: 8) { (try? Data(contentsOf: copy)) == bytes }
        XCTAssertEqual(try Data(contentsOf: outbound), bytes)
        XCTAssertEqual(try Data(contentsOf: inbound), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: localFolder.path), [copy.lastPathComponent])
    }
}

extension StreamTests {
    /// Use a private paired fixture. No preferences on the running Studio change.
    @MainActor
    func testPairedQualityControls() throws {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires the local SillHost CLI")
        }
        let host = try Fixture(host: path)
        try host.start(still: true)
        defer { host.stop() }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(host.port)))
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        var state: HostSettingsState?
        var ready = false
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { event in
            DispatchQueue.main.async {
                if case .ready(let list) = event { ready = list.active == .desktop }
                if case .settings(let update) = event { state = update }
            }
        }
        defer { viewer.stop() }
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
        viewer.start(code: host.code)
        try waitFor("paired controls") { ready && state?.sessionPaired == true && state?.stream != nil }
        let initial = try XCTUnwrap(state)
        let rate = try XCTUnwrap(SettingsChoices.bitrate.first { $0 != initial.settings.bitrate })
        let fps = try XCTUnwrap(SettingsChoices.frameRates(offered: initial.frameRates)
            .first { $0 != initial.settings.maxFPS })
        viewer.change(.rate(rate))
        try waitFor("bitrate acknowledged") { state?.settings.bitrate == rate }
        viewer.change(.fps(fps))
        try waitFor("frame rate acknowledged") { state?.settings.maxFPS == fps }
        viewer.change(.speed(!initial.settings.prioritizeSpeed))
        try waitFor("speed acknowledged") {
            state?.settings.prioritizeSpeed == !initial.settings.prioritizeSpeed && state?.stream != nil
        }
        XCTAssertEqual(state?.settings.bitrate, rate)
        XCTAssertEqual(state?.settings.maxFPS, fps)
        let live = try XCTUnwrap(state?.stream)
        XCTAssertLessThanOrEqual(live.fps, fps)
        XCTAssertGreaterThan(live.mbps, 0)
        XCTAssertGreaterThan(live.width, 0)
        XCTAssertGreaterThan(live.height, 0)
    }
}

#if DEBUG
extension StreamTests {
    @MainActor
    func testConnectionDiagnostics() throws {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Use the loopback test host")
        }
        let env = ProcessInfo.processInfo.environment
        let legacy = env["SILL_TEST_LEGACY_QUEUE"] == "1"
        let bench = env["SILL_TEST_DIAGNOSTIC_COST"] == "1"
        let fixture = try Fixture(host: path)
        try fixture.start(diagnostics: true)
        defer { fixture.stop() }
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = CGRect(x: 0, y: 0, width: 480, height: 300)
        defer { withExtendedLifetime(layer) {} }
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        var restricted = false
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true),
                                   sink: VideoSink(renderer: layer.sampleBufferRenderer)) { event in
            if case .ready(let list) = event { DispatchQueue.main.async { restricted = list.locked == true } }
        }
        viewer.fit(Picture.viewport(mode: .fit, pixels: layer.frame.size, screen: nil, fps: 30))
        viewer.testMedia(.pass)
        viewer.start(code: fixture.code)
        defer { viewer.stop() }
        let panel = DiagnosticPanel()
        defer { panel.close() }
        var latest: StreamDiagnostics?
        var events = 0
        func enable() {
            viewer.diagnose { report in
                latest = report
                panel.update(report)
                panel.contentView?.layoutSubtreeIfNeeded()
                events += 1
            }
        }
        func pause(_ seconds: Double) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        try waitFor("synthetic stream") { viewer.mediaCounters.frames > 10 }
        enable()
        try waitFor("received dimensions, parsed HEVC and queue") {
            guard let value = latest else { return false }
            return value.width != nil && value.color != nil && value.admitted >= 15 &&
                (legacy || value.pendingBytes != nil)
        }
        let report = try XCTUnwrap(latest)
        XCTAssertEqual(report.queueSupported, !legacy)
        XCTAssertEqual(report.pendingBytes == nil, legacy)
        XCTAssertEqual(report.noProgressMS == nil, legacy)
        XCTAssertNotNil(report.maxSubmissionGapMS)
        XCTAssertEqual(report.color, .c420)
        XCTAssertEqual(report.requestedColor, .c420)
        XCTAssertEqual(report.requestedWidth, 480)
        XCTAssertEqual(report.requestedHeight, 300)
        let text = String(decoding: try report.encoded(), as: UTF8.self)
        for sensitive in ["127.0.0.1", fixture.code, "Fixture", "clipboard", "key", "window", "address"] {
            XCTAssertFalse(text.contains(sensitive))
        }
        print("QUEUECHECK", legacy ? "legacy" : "extended", report.width ?? -1, report.height ?? -1,
              report.color?.rawValue ?? "-", report.pendingBytes.map(String.init) ?? "-", report.displayChanges)
        viewer.diagnose(nil)
        pause(0.3)
        let closed = events
        pause(0.7)
        XCTAssertEqual(events, closed)

        if bench {
            let reverse = env["SILL_TEST_COST_REVERSE"] == "1"
            for (index, enabled) in [reverse, !reverse, !reverse, reverse].enumerated() {
                latest = nil
                if enabled { enable() } else { viewer.diagnose(nil) }
                pause(1.3)
                let initial = viewer.mediaCounters
                let start = ProcessInfo.processInfo.systemUptime
                let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                pause(4)
                let used = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e9
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let frames = viewer.mediaCounters.frames - initial.frames
                XCTAssertEqual(latest != nil, enabled)
                XCTAssertGreaterThan(frames, 0)
                print("DIAGCOST", index, enabled ? 1 : 0, elapsed, 100 * used / elapsed, frames,
                      latest?.maxSubmissionGapMS ?? -1, latest?.maxDisplayGapMS ?? -1,
                      latest?.displayChanges ?? -1, latest?.pendingBytes.map(String.init) ?? "-")
            }
        }
        latest = nil
        enable()
        viewer.testMedia(.silence)
        try waitFor("recovery cause", timeout: 8) { latest?.recovery != nil }
        print("DIAGREPAIR", latest?.recovery?.rawValue ?? "-")
        viewer.testMedia(.repair)
        let prior = viewer.mediaCounters.frames
        try waitFor("renewed video") { viewer.mediaCounters.frames > prior }
        // The .repair filter discards every delta until explicitly removed.
        viewer.testMedia(.pass)
        try waitFor("delta frames resumed") { viewer.mediaCounters.frames > prior + 5 }
        try fixture.simulateLock(true)
        try waitFor("restricted diagnostics", timeout: 8) { restricted && latest == nil }
        XCTAssertNil(viewer.testDiagnosticRepair)
        let beforeUnlock = viewer.mediaCounters
        let unlockedAt = ProcessInfo.processInfo.systemUptime
        try fixture.simulateLock(false)
        try waitFor("diagnostics reset", timeout: 8) {
            guard let report = latest else { return false }
            return !restricted && report.admitted > 0 && (legacy || report.pendingBytes != nil)
        }
        let extra = viewer.mediaCounters.repairRequests - beforeUnlock.repairRequests
        if extra == 0 { XCTAssertNotEqual(latest?.recovery, .missingProgress) }
        if latest?.recovery == .missingProgress { XCTAssertGreaterThan(extra, 0) }
        print("DIAGRESET", extra, latest?.recovery?.rawValue ?? "none",
              ProcessInfo.processInfo.systemUptime - unlockedAt, latest?.admitted ?? 0)
    }
}
#endif

#if DEBUG
extension StreamTests {
    @MainActor
    func testUnlockFlow() throws {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else {
            throw XCTSkip("Requires a synthetic host")
        }
        let fixture = try Fixture(host: path)
        try fixture.start(diagnostics: true)
        defer { fixture.stop() }
        let layer = AVSampleBufferDisplayLayer()
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        defer { withExtendedLifetime(layer) {} }
        let probe = KeyframeProbe()
        probe.attach(sink)
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        var locked = false
        var keyAt: Double?
        var reported: Double?
        var retries = 0
        var waiting = false
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { event in
            DispatchQueue.main.async {
                if case .ready(let list) = event { locked = list.locked == true }
                if case .retrying = event { retries += 1 }
            }
        }
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
        viewer.testMedia(.pass)
        viewer.start(code: fixture.code)
        defer { viewer.stop() }
        probe.decoded = { size, at in
            if waiting && !locked && keyAt == nil && size == CGSize(width: 480, height: 300) { keyAt = at }
        }
        try waitFor("initial video") { viewer.mediaCounters.frames > 15 }
        let conditions = ProcessInfo.processInfo.environment["SILL_TEST_UNLOCK_REPEAT"] == "1"
            ? [false,true,true,false] : [false]
        for (index, on) in conditions.enumerated() {
            if on {
                viewer.diagnose { value in
                    if waiting, !locked, reported == nil, let value, value.admitted > 0, value.pendingBytes != nil {
                        reported = ProcessInfo.processInfo.systemUptime
                    }
                }
            } else { viewer.diagnose(nil) }
            try fixture.simulateLock(true)
            try waitFor("synthetic restriction") { locked }
            RunLoop.current.run(until: Date().addingTimeInterval(0.7))
            keyAt = nil
            reported = nil
            viewer.beginUnlockTrace()
            let before = viewer.mediaCounters
            waiting = true
            let start = ProcessInfo.processInfo.systemUptime
            try fixture.simulateLock(false)
            try waitFor("unrestricted keyframe", timeout: 10) {
                !locked && keyAt != nil && viewer.unlockTrace["accepted"] != nil && (!on || reported != nil)
            }
            waiting = false
            RunLoop.current.run(until: Date().addingTimeInterval(1.25))
            let trace = viewer.unlockTrace
            func ms(_ at: Double?) -> Int { at.map { Int((($0 - start) * 1000).rounded()) } ?? -1 }
            let clear = try XCTUnwrap(trace["clear"])
            XCTAssertGreaterThanOrEqual(clear - start, 1.9)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(keyAt), clear)
            XCTAssertEqual(retries, 0)
            let after = viewer.mediaCounters
            print("UNLOCK", index, on ? 1 : 0, ms(clear), ms(trace["delta"]), ms(trace["ask"]),
                  ms(trace["sent"]), ms(trace["config"]), ms(trace["key"]), ms(trace["accepted"]),
                  ms(keyAt), ms(reported), ms(trace["repair"]), after.requests - before.requests,
                  after.repairRequests - before.repairRequests, after.rateLimited - before.rateLimited)
        }
    }
}
#endif

#if DEBUG
extension StreamTests {
    // Count separate glyphs in the rendered field, independent of the host's input counter.
    private func fieldInk(_ renderer: AVSampleBufferVideoRenderer, _ ci: CIContext) -> Int? {
        guard #available(macOS 14.4, *), let pixel = renderer.displayedPixelBuffer(),
              CVPixelBufferGetWidth(pixel) == 480, CVPixelBufferGetHeight(pixel) == 300 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 480 * 48 * 4)
        bytes.withUnsafeMutableBytes {
            ci.render(CIImage(cvPixelBuffer: pixel), toBitmap: $0.baseAddress!, rowBytes: 480 * 4,
                      bounds: CGRect(x: 0, y: 126, width: 480, height: 48), format: .BGRA8,
                      colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        guard bytes[479 * 4 + 1] > 180 else { return nil }
        var spans = 0, width = 0
        for x in 0..<480 {
            var ink = 0
            for y in 0..<48 where bytes[(y * 480 + x) * 4 + 1] < 115 { ink += 1 }
            width = ink >= 2 ? width + 1 : 0
            if width == 3 { spans += 1 }
        }
        return spans
    }

    @MainActor
    func testSyntheticFieldTiming() throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Needs renderer buffer observation") }
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SILL_VIEWER_TEST_HOST"], env["SILL_FIELD_TIMING"] != nil else {
            throw XCTSkip("Requires the DEBUG synthetic field fixture")
        }
        let order = env["SILL_FIELD_TIMING"] == "reverse" ? ["secure", "plain"] : ["plain", "secure"]
        for kind in order {
            try fieldTiming(host: path, kind: kind)
        }
    }

    @MainActor
    private func fieldTiming(host: String, kind: String) throws {
        let fixture = try Fixture(host: host)
        defer { fixture.stop() }
        try fixture.start(field: kind)
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 120, height: 75)
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView?.wantsLayer = true
        let layer = AVSampleBufferDisplayLayer()
        layer.frame = rect
        window.contentView?.layer?.addSublayer(layer)
        if let box = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: box.minX + 12, y: box.minY + 12))
        }
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        defer { withExtendedLifetime(layer) {} }
        let ci = CIContext(options: [.cacheIntermediates: false])
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: String(fixture.port)))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { _ in }
        viewer.fit(Picture.viewport(mode: .fit, pixels: CGSize(width: 480, height: 300), screen: nil, fps: 30))
        viewer.testMedia(.pass)
        viewer.start(code: fixture.code)
        defer { viewer.stop() }
        try waitFor("initial field frames") { viewer.mediaCounters.frames >= 12 }
        let buffer = layer.sampleBufferRenderer
        if #available(macOS 14.4, *) {
            print("PIXELS", buffer.displayedPixelBuffer().map { CVPixelBufferGetWidth($0) } ?? 0,
                  buffer.displayedPixelBuffer().map { CVPixelBufferGetHeight($0) } ?? 0)
        }
        try waitFor("empty field", timeout: 3) { self.fieldInk(layer.sampleBufferRenderer, ci) == 0 }
        print("TRIAL", kind)
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        var observed = 0
        func sample() {
            if let n = fieldInk(layer.sampleBufferRenderer, ci), n != observed {
                print("INK", n, now())
                XCTAssertGreaterThan(n, observed)
                observed = n
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.003))
        }
        for i in 1...16 {
            let start = now()
            viewer.input(.key(hidUsage: 0x2c, down: true, modifiers: 0))
            viewer.input(.key(hidUsage: 0x2c, down: false, modifiers: 0))
            print("SENT", i, start)
            let interval = i <= 4 ? 0.24 : (i <= 8 ? 0.075 : 0.025)
            while now() < start + interval { sample() }
        }
        let deadline = now() + 2
        while observed != 16 && now() < deadline { sample() }
        let hold = now() + 0.14
        while now() < hold { sample() }
        let events = fixture.fieldTrace()
        for event in events { print(event) }
        XCTAssertEqual(events.count, 16)
        XCTAssertEqual(observed, 16)
    }
}
#endif
