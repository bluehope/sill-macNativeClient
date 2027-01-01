#if DEBUG
import AVFoundation
import StreamProtocol
import XCTest
@testable import MacViewerKit

final class DesktopGateTests: XCTestCase {
    @MainActor
    func testDesktopInputAcrossPresentationBoundaries() throws {
        let layer = AVSampleBufferDisplayLayer()
        defer { withExtendedLifetime(layer) {} }
        let sink = VideoSink(renderer: layer.sampleBufferRenderer)
        let address = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: address, store: PairingStore(memoryOnly: true), sink: sink) { _ in }
        let sample = try hevcSample(width: 1024, height: 512)
        let config = StreamSettings(maxFPS: 30, bitrate: 8_000_000, captureScale: 2, prioritizeSpeed: false,
                                    virtualDisplay: false, directWireless: false, sendAudio: false,
                                    virtualDesktop: true, virtualDesktopApps: false)
        let settings = HostSettingsState(settings: config, persistent: false, virtualDisplayAvailable: true,
                                         softwareEncoder: true, sessionPaired: true)
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        list.gestures = TrackpadGesture.generation
        var sent = [StreamMessageKind]()
        viewer.inspectReplaySend = { if $0 == .input || $0 == .gesture { sent.append($0) } }
        func deliver(_ kind: StreamMessageKind, _ data: Data, key: Bool = false) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: key, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        func probe(_ phase: String, expected: [StreamMessageKind]) {
            viewer.input(.key(hidUsage: 0x2c, down: true, modifiers: 0))
            viewer.input(.key(hidUsage: 0x2c, down: false, modifiers: 0))
            viewer.input(.pointer(.leftDown, x: 0.5, y: 0.5))
            viewer.input(.pointer(.leftUp, x: 0.5, y: 0.5))
            viewer.gesture(TrackpadGesture.names[0], from: .desktop)
            _ = viewer.replaySurfaces // Wait for the serial transport queue.
            print(phase.hasPrefix("stop-") ? "DisplayGate" : "DesktopGate", phase, sent.count, expected.count)
            XCTAssertEqual(sent, expected, phase)
            sent.removeAll()
        }
        for phase in ["first", "lock", "unlock", "away", "return", "reconnect"] {
            if phase == "reconnect" { viewer.replayDisconnect() }
            list.locked = phase == "lock" || phase == "away"
            list.offConsole = phase == "away"
            try deliver(.hostSettings, Wire.encode(settings))
            try deliver(.windowList, Wire.encode(list))
            probe(phase + "-list", expected: [])
            try deliver(.parameterSets, sample.0.encoded())
            probe(phase + "-config", expected: [])
            try deliver(.frame, sample.1)
            XCTAssertTrue(sink.needsKeyframe)
            probe(phase + "-delta", expected: [])
            try deliver(.frame, sample.1, key: true)
            XCTAssertTrue(sent.isEmpty, "Never replay earlier input")
            let normal: [StreamMessageKind] = [.input, .input, .input, .input]
            let allowed: [StreamMessageKind] = phase == "away" ? [] : phase == "lock" ? normal : normal + [.gesture]
            probe(phase + "-key", expected: allowed)
            try deliver(.windowList, Wire.encode(list))
            probe(phase + "-repeat", expected: allowed)
        }

        // Both stops use identical dimensions and HEVC parameters.
        let live: [StreamMessageKind] = [.input, .input, .input, .input, .gesture]
        func announce(_ count: Int, _ number: Int, virtual: Int? = nil) throws {
            list.desktopDisplays = count
            list.desktopDisplay = number
            list.desktopVirtual = virtual
            try deliver(.windowList, Wire.encode(list))
        }
        try announce(2, 1)
        probe("stop-added", expected: live)
        for (label, number, virtual) in [("second", 2, nil), ("first", 1, nil), ("virtual", 2, 2)] {
            try announce(2, number, virtual: virtual)
            probe("stop-" + label + "-list", expected: [])
            try deliver(.parameterSets, sample.0.encoded())
            probe("stop-" + label + "-config", expected: [])
            try deliver(.frame, sample.1)
            probe("stop-" + label + "-delta", expected: [])
            try deliver(.frame, sample.1, key: true)
            XCTAssertTrue(sent.isEmpty, "Never replay earlier input")
            probe("stop-" + label + "-key", expected: live)
            try announce(2, number, virtual: virtual)
            probe("stop-" + label + "-repeat", expected: live)
        }
        try announce(3, 3, virtual: 3)
        probe("stop-renumber-virtual", expected: live)
        try announce(3, 3)
        probe("stop-physical-at-same-number", expected: [])
        try deliver(.parameterSets, sample.0.encoded())
        try deliver(.frame, sample.1, key: true)
        probe("stop-physical-key", expected: live)
    }
}
#endif
