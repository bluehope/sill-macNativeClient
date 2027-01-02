import CoreMedia
import Foundation
import Network
import ScreenCaptureKit
import StreamProtocol

/// The windows streamed beside the one picked (kinds 29 to 31): the Mac client shows each of this Mac's windows as a window
/// of its own, all of them live. The shape on the wire and the server's rule are Ashleigh Hopkins's (#66). There, the
/// windows moved to a display of Sill's own; here each stays where it is on the Mac and is captured alone.
///
/// Each has its own capture and encoder, at a lower rate than the main stream (SideStreamRequest: 15 a second unless asked
/// otherwise, 30 at most) and at the same resolution, so a window keeps its sharpness when another is used. The main stream
/// never waits for them (StreamServer.sendSide). The window the main stream shows is never also one of these. One whose
/// capture or encoder fails is left alone for 10 s. Nothing is captured for a device that asks for none, nor while this Mac
/// is locked. Main actor.
@MainActor
final class SideStreams {
    /// At most this many at once, windows and displays, the first asked first.
    static let maxWindows = 6
    private static let retryAfter: TimeInterval = 10

    /// What the coordinator says of the stream now, read at each look.
    struct Now {
        /// False while this Mac is locked: nothing streams beside the main one.
        var allowed: Bool
        var mainWindow: UInt32?
        /// The display the Desktop streams, by the ID a device knows it by.
        var mainDisplay: UInt32?
        /// The main stream's bitrate for each of its frames a second.
        var bitratePerFrame: Int
        var prioritizeSpeed: Bool
        var software: Bool
        /// The main stream's, so every window has the same.
        var color: VideoColor
    }

    private final class Stream {
        let width: Int, height: Int, fps: Int
        let capture = WindowCapture()
        let encoder: HEVCEncoder
        init(width: Int, height: Int, fps: Int, encoder: HEVCEncoder) {
            (self.width, self.height, self.fps, self.encoder) = (width, height, fps, encoder)
        }
    }

    private let server: StreamServer
    private let now: () -> Now
    /// What one asked for shows, and the pixels its capture would have now: a window's, or one of the Desktop's other displays'
    /// (DesktopWindow). Nil for one that is not there.
    private let source: (UInt32) -> Source?
    struct Source {
        var filter: SCContentFilter
        var width: Int, height: Int
        var of: CaptureAsk.Of
    }

    private var asked: [ObjectIdentifier: (connection: NWConnection, windows: [UInt32], fps: Int)] = [:]
    private var streams: [UInt32: Stream] = [:]
    private var failedAt: [UInt32: TimeInterval] = [:]
    /// Windows whose sharing the person at this Mac stopped: left alone until a device picks them.
    private var stoppedByPerson: Set<UInt32> = []
    private var looking = false, lookAgain = false
    /// The encoders by window, for the server's keyframe requests on its network queue.
    private let encoders = Encoders()

    init(server: StreamServer, now: @escaping () -> Now, source: @escaping (UInt32) -> Source?) {
        (self.server, self.now, self.source) = (server, now, source)
        server.onSideKeyframeNeeded = { [encoders] window in encoders.get(window)?.requestKeyframe() }
    }

    func request(_ request: SideStreamRequest, from connection: NWConnection) {
        var seen = Set<UInt32>()
        let windows = request.windows.filter { seen.insert($0).inserted }
        let fps = min(max(request.fps ?? SideStreamRequest.defaultFPS, 1), SideStreamRequest.maxFPS)
        asked[ObjectIdentifier(connection)] = windows.isEmpty ? nil : (connection, windows, fps)
        changed()
    }

    func deviceLeft(_ id: ObjectIdentifier) {
        if asked.removeValue(forKey: id) != nil { changed() }
    }

    /// Whether any device shows this Mac's windows as its own: a Mac client.
    var wanted: Bool { !asked.isEmpty }
    func asked(by device: ObjectIdentifier) -> Bool { asked[device] != nil }
    func streams(_ window: UInt32) -> Bool { streams[window] != nil }

    /// The window list, the main stream, the lock or its quality may have changed. Costs nothing with nothing asked or running.
    func changed() {
        guard !asked.isEmpty || !streams.isEmpty else { return }
        Task { await look() }
    }

    /// Brings what runs to what is asked, one look at a time. A change meanwhile is looked at after it.
    private func look() async {
        if looking { lookAgain = true; return }
        looking = true
        defer { looking = false }
        repeat {
            lookAgain = false
            await lookOnce()
        } while lookAgain
    }

    private func lookOnce() async {
        let now = self.now(), time = ProcessInfo.processInfo.systemUptime
        if asked.isEmpty { stoppedByPerson = [] }
        if let main = now.mainWindow { stoppedByPerson.remove(main) }
        failedAt = failedAt.filter { time - $0.value < Self.retryAfter }

        var wanted: [UInt32: (source: Source, fps: Int, watchers: [NWConnection])] = [:]
        for device in now.allowed ? Array(asked.values) : [] {
            for id in device.windows where id != now.mainWindow && id != now.mainDisplay.map(DesktopWindow.id) && failedAt[id] == nil && !stoppedByPerson.contains(id) {
                if let known = wanted[id] {
                    wanted[id] = (known.source, max(known.fps, device.fps), known.watchers + [device.connection])
                } else if wanted.count < Self.maxWindows, let source = source(id) {
                    wanted[id] = (source, device.fps, [device.connection])
                }
            }
        }
        server.setSideWatchers(wanted.mapValues(\.watchers))
        for (id, stream) in streams {
            if let want = wanted[id], want.source.width == stream.width, want.source.height == stream.height, want.fps == stream.fps,
               stream.encoder.color == now.color { continue }
            await stop(id)
        }
        for (id, want) in wanted where streams[id] == nil { await start(id, want.source, fps: want.fps, now) }
    }

    private func start(_ id: UInt32, _ source: Source, fps: Int, _ now: Now) async {
        let (width, height) = (source.width, source.height)
        do {
            let encoder = try HEVCEncoder(width: width, height: height, fps: fps, bitrate: max(2_000_000, now.bitratePerFrame * fps),
                                          prioritizeSpeed: now.prioritizeSpeed, software: now.software, quiet: true, color: now.color)
            let stream = Stream(width: width, height: height, fps: fps, encoder: encoder)
            encoder.onEncoded = { [server] data, _, sets, _ in server.sendSide(window: id, parameterSets: sets, frame: data) }
            encoder.onHung = { [weak self, weak stream] in
                Task { @MainActor in await self?.failed(id, stream, "its encoder stopped answering") }
            }
            stream.capture.onFrame = { [weak encoder] picture, pts in encoder?.encode(picture, pts: pts) }
            stream.capture.onStopped = { [weak self, weak stream] error in
                let error = error as NSError
                let person = CaptureRestart.cause(domain: error.domain, code: error.code) == .person
                Task { @MainActor in
                    if person { self?.stoppedByPerson.insert(id) }
                    await self?.failed(id, stream, person ? "stopped at this Mac" : CaptureRestart.codeWords(domain: error.domain, code: error.code) ?? error.localizedDescription)
                }
            }
            streams[id] = stream
            encoders.set(id, encoder)
            try await stream.capture.start(filter: source.filter, width: width, height: height, fps: fps,
                                           showsCursor: false, color: now.color, of: source.of, again: false)
            try stream.capture.commit()
            print("Side stream: \(DesktopWindow.display(of: id).map { "display \($0)" } ?? "window \(id)") at \(width)×\(height), \(fps) fps")
        } catch {
            await failed(id, streams[id], "it did not start: \(error.localizedDescription)")
        }
    }

    private func failed(_ id: UInt32, _ stream: Stream?, _ why: String) async {
        if let stream, streams[id] !== stream { return }     // one already stopped
        print("Side stream: window \(id) ended, \(why)")
        failedAt[id] = ProcessInfo.processInfo.systemUptime
        await stop(id)
    }

    /// Every picture beside the main one whole again.
    func refresh() { for stream in streams.values { stream.encoder.requestKeyframe() } }

    private func stop(_ id: UInt32) async {
        guard let stream = streams.removeValue(forKey: id) else { return }
        encoders.set(id, nil)
        await stream.capture.stop()
        stream.capture.onFrame = nil
    }

    private final class Encoders: @unchecked Sendable {
        private let lock = NSLock()
        private var byWindow: [UInt32: HEVCEncoder] = [:]
        func get(_ id: UInt32) -> HEVCEncoder? { lock.withLock { byWindow[id] } }
        func set(_ id: UInt32, _ encoder: HEVCEncoder?) { lock.withLock { byWindow[id] = encoder } }
    }
}
