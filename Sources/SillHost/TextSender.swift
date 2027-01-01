import Foundation
import CoreVideo
import StreamProtocol

/// Only the most recently encoded BGRA surface survives a burst. The timer
/// captures a token, never the 5K buffer. Compression runs off the VT callback.
final class TextSender: @unchecked Sendable {
    private let lock = NSLock()
    private let work = DispatchQueue(label: "sill.text.settle", qos: .utility)
    private var latest: CVPixelBuffer?
    private var token = 0.0
    private var point = (0.5, 0.5)
    private var cache = TextRegionCache()
    private var reuse = false
    private var lastMiss: Double?
    var caching: Bool {
        get { lock.withLock { reuse } }
        set { lock.withLock { reuse = newValue; if !reuse { cache = TextRegionCache() } } }
    }

    func missed(_ reference: Data, at stamp: Double) {
        let packet = lock.withLock { () -> Data? in
            guard on, reuse, token == stamp, lastMiss != stamp, let bytes = cache.resend(reference) else { return nil }
            if let patch = cache.resolve(reference) { cache.remember(patch, stamp: stamp, packet: bytes) }
            lastMiss = stamp
            return bytes
        }
        if let packet { send(StreamMessage(kind: .macText, timestamp: stamp, isKeyframe: false, payload: packet)) }
    }

    private var on = false
    private let send: (StreamMessage) -> Void

    init(send: @escaping (StreamMessage) -> Void) { self.send = send }

    var enabled: Bool {
        get { lock.withLock { on } }
        set {
            lock.withLock {
                on = newValue
                if !on { latest = nil; token = 0; cache = TextRegionCache() }
            }
        }
    }

    func focus(_ x: Double, _ y: Double) {
        guard (0...1).contains(x), (0...1).contains(y) else { return }
        lock.withLock { point = (x, y) }
    }

    func offer(_ image: CVPixelBuffer, stamp: Double) {
        guard lock.withLock({
            guard on else { return false }
            latest = image
            token = stamp
            return true
        }) else { return }
        work.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in self?.settle(stamp) }
    }

    private func settle(_ stamp: Double) {
        let (image, xy) = lock.withLock { () -> (CVPixelBuffer?, (Double, Double)) in
            guard token == stamp, on else { return (nil, point) }
            defer { latest = nil }
            return (latest, point)
        }
        guard let image else { return }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let region = Focus(x: max(0, min(w - Detail.w, Int(xy.0 * Double(w)) - Detail.w / 2)),
                           y: max(0, min(h - Detail.h, Int(xy.1 * Double(h)) - Detail.h / 2)),
                           width: w, height: h)
        guard let raw = Region.copy(image, region) else { return }
        let patch = TextPatch(region: region, bgra: raw)
        if let reference = lock.withLock({ on && reuse && token == stamp ? cache.reference(patch) : nil }) {
            send(StreamMessage(kind: .macTextRef, timestamp: stamp, isKeyframe: false, payload: reference))
            return
        }
        guard let packet = patch.encoded(), lock.withLock({
            guard on && token == stamp else { return false }
            if reuse { cache.remember(patch, stamp: stamp, packet: packet) }
            return true
        }) else { return }
        send(StreamMessage(kind: .macText, timestamp: stamp, isKeyframe: false, payload: packet))
    }
}
