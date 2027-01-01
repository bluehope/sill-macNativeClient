import AVFoundation
import SillAudio
import StreamProtocol

package struct MenuCursor {
    package private(set) var version: Int?
    package private(set) var entries: [MacMenuItem] = []
    package private(set) var heading = ""
    private var pending: Int?

    package init() {}
    package mutating func wait(for token: Int) { pending = token }

    @discardableResult
    package mutating func accept(_ menu: MacMenu) -> Bool {
        if menu.stale != true, let roots = menu.menus, let version = menu.version {
            self.version = version
            entries = roots
            heading = menu.app ?? "Studio"
            pending = nil
            return true
        }
        guard let pending, menu.answering == pending else { return false }
        self.pending = nil
        guard menu.stale != true, menu.version == version, let children = menu.items else {
            self = MenuCursor()
            return true
        }
        heading = menu.menu ?? ""
        entries = children
        return true
    }
}

package enum TextTransfer {
    package static func accepts(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= Clipboard.maxTextBytes &&
        Wire.encode(Clipboard(text: text)).count <= StreamMessage.maxClientPayload
    }
}

struct SoundSequence {
    var epoch: Int?
    var next: UInt32?
    mutating func accept(_ packets: AudioPackets) -> Bool? {
        guard packets.epoch == epoch, !packets.packets.isEmpty else { return nil }
        if let next, Int32(bitPattern: packets.seq &- next) < 0 { return nil }
        let reset = packets.segmentStart || packets.seq != next
        next = packets.seq &+ UInt32(packets.packets.count)
        return reset
    }
}

/// No device or engine is created before opt-in and a valid stream format.
/// Serial audio work stays off the network queue. Stale queued audio is dropped.
final class MacSound {
    private let work = DispatchQueue(label: "sill.viewer.audio", qos: .userInitiated)
    private var sequence = SoundSequence()
    private var decoder: AudioDecoder?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var generation = 0
    private var queued = 0
    private var prime = 0
    private var trim = 0

    #if DEBUG
    struct OfflineCounts {
        var formats = 0, packets = 0, frames = 0, errors = 0
        struct Render {
            let generation, epoch: Int
            let sequence: UInt32
            let source, mixed: Double
            let frames: Int
        }
        var renders: [Render] = []
    }
    // Written and sampled only on the session queue before handing off to audio.
    var testPacketStamp: Double?
    private var offline: OfflineCounts?
    func enableOffline() { work.sync { precondition(engine == nil); offline = OfflineCounts() } }
    var offlineCounts: OfflineCounts? { work.sync { offline } }
    #endif

    func stop() { work.async { self.reset() } }

    private func reset() {
        generation &+= 1
        queued = 0
        sequence = SoundSequence()
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        decoder = nil
    }

    func receive(_ data: Data) {
        #if DEBUG
        let stamp = testPacketStamp
        #endif
        let arrived = ProcessInfo.processInfo.systemUptime
        work.async {
            guard let message = AudioMessage.parse(data) else { return }
            switch message {
            case .format(let f):
                self.reset()
                guard f.codec == AudioCodec.aacELD, f.sampleRate == 48000, f.channels == 2,
                      let epoch = f.epoch, (0...65535).contains(epoch),
                      let count = f.framesPerPacket, count == 480 || count == 512,
                      let cookie = f.cookie, !cookie.isEmpty,
                      let decoder = try? AudioDecoder(framesPerPacket: count, cookie: cookie),
                      let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else { return }
                let engine = AVAudioEngine(), player = AVAudioPlayerNode()
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                #if DEBUG
                if self.offline != nil {
                    do {
                        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 8192)
                        self.offline?.formats += 1
                    } catch {
                        self.offline?.errors += 1
                        return
                    }
                }
                #endif
                do { try engine.start() } catch { return }
                self.engine = engine
                self.player = player
                self.decoder = decoder
                self.sequence.epoch = epoch
                self.prime = min(max(0, f.primingFrames ?? 0), 8192)
                player.play()
            case .packets(let batch):
                guard ProcessInfo.processInfo.systemUptime - arrived < 0.25,
                      let reset = self.sequence.accept(batch), let player = self.player,
                      let decoder = self.decoder else { return }
                if reset {
                    decoder.reset()
                    // A late join or a gap can leave the first AAC packet without
                    // decoder history. A real segment start needs only codec priming.
                    self.trim = batch.segmentStart ? self.prime : decoder.framesPerPacket
                }
                #if DEBUG
                var offset = 0
                #endif
                for packet in batch.packets {
                    #if DEBUG
                    defer { offset += 1 }
                    #endif
                    guard let pcm = decoder.decode(packet) else { continue }
                    let skip = min(self.trim, pcm.left.count)
                    self.trim -= skip
                    let count = pcm.left.count - skip
                    guard count > 0, self.queued + count <= 12000,
                          let buffer = AVAudioPCMBuffer(pcmFormat: player.outputFormat(forBus: 0), frameCapacity: AVAudioFrameCount(count)),
                          let channels = buffer.floatChannelData else { continue }
                    buffer.frameLength = buffer.frameCapacity
                    pcm.left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress! + skip, count: count) }
                    pcm.right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress! + skip, count: count) }
                    #if DEBUG
                    if self.offline != nil {
                        guard let engine = self.engine, engine.isInManualRenderingMode,
                              let output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                            frameCapacity: buffer.frameLength) else {
                            self.offline?.errors += 1
                            return
                        }
                        player.scheduleBuffer(buffer)
                        do {
                            let result = try engine.renderOffline(buffer.frameLength, to: output)
                            if result == .success && output.frameLength == buffer.frameLength {
                                self.offline?.packets += 1
                                self.offline?.frames += Int(output.frameLength)
                                if let stamp, (self.offline?.renders.count ?? 0) < 4096 {
                                    let sample = offset * decoder.framesPerPacket + skip - self.prime
                                    self.offline?.renders.append(.init(generation: self.generation,
                                        epoch: batch.epoch, sequence: batch.seq &+ UInt32(offset),
                                        source: stamp + Double(sample) / 48000,
                                        mixed: ProcessInfo.processInfo.systemUptime, frames: count))
                                }
                            } else { self.offline?.errors += 1 }
                        } catch { self.offline?.errors += 1 }
                        continue
                    }
                    #endif
                    let generation = self.generation
                    self.queued += count
                    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak owner = self] _ in
                        guard let owner else { return }
                        owner.work.async { if owner.generation == generation { owner.queued -= count } }
                    }
                }
            }
        }
    }
}
