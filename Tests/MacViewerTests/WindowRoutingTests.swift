#if DEBUG
import AVFoundation
import StreamProtocol
import XCTest
@testable import MacViewerKit

final class WindowRoutingTests: XCTestCase {
    @MainActor
    func testEarlyKeyDoesNotReplaceHeldWindow() throws {
        let layers = (0..<3).map { _ in AVSampleBufferDisplayLayer() }
        defer { withExtendedLifetime(layers) {} }
        let outputs = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
        let destination = try XCTUnwrap(Destination(host: "127.0.0.1", port: "9000"))
        let viewer = ViewerSession(address: destination, store: PairingStore(memoryOnly: true), sink: outputs[0]) { _ in }
        var keys = [[Int32]](repeating: [], count: 3)
        var requests = 0
        viewer.inspectReplaySend = { if $0 == .keyframeRequest { requests += 1 } }
        for i in 0..<3 {
            outputs[i].inspectKeyframe = { sample in
                if let format = CMSampleBufferGetFormatDescription(sample) {
                    keys[i].append(CMVideoFormatDescriptionGetDimensions(format).width)
                }
            }
        }
        let items = [1, 2].map {
            WindowInfo(id: UInt32($0), title: "Test", appName: "Test", bundleID: "qa", width: 480, height: 300)
        }
        func send(_ kind: StreamMessageKind, _ data: Data) throws {
            let packet = StreamMessage(kind: kind, timestamp: 1, isKeyframe: kind == .frame, payload: data)
            let header = try XCTUnwrap(StreamMessage.parseHeader(packet.serialized().prefix(StreamMessage.headerLength)))
            viewer.replay(header, data)
        }
        func announce(_ source: StreamSource) throws {
            try send(.windowList, Wire.encode(WindowList(macName: "Test", windows: items, active: source)))
        }
        func key(_ sample: (ParameterSets, Data)) throws {
            try send(.parameterSets, sample.0.encoded())
            try send(.frame, sample.1)
        }
        let first = try hevcSample(width: 960, height: 784)
        let second = try hevcSample(width: 1040, height: 864)
        try announce(.desktop)
        viewer.attach(outputs[1], to: 1)
        viewer.attach(outputs[2], to: 2)
        viewer.select(.window(2))
        try announce(.window(2))
        try key(second)
        XCTAssertEqual(keys, [[], [], [1040]])
        viewer.select(.window(1))
        // A capture can produce its first frame before the new list arrives.
        try key(first)
        XCTAssertEqual(keys, [[], [], [1040]])
        try announce(.window(1))
        try announce(.window(1))
        XCTAssertEqual(requests, 1)
        try key(first)
        XCTAssertEqual(keys, [[], [960], [1040]])
        // Identical dimensions are not proof of ownership either.
        viewer.select(.window(2))
        try key(first)
        try send(.frame, first.1)
        XCTAssertEqual(keys, [[], [960], [1040]])
        try announce(.window(2))
        try key(second)
        XCTAssertEqual(keys, [[], [960], [1040, 1040]])
    }
}
#endif
