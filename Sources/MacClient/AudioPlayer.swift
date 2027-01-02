import AVFoundation
import SillAudio
import StreamProtocol

/// Whether the next packets follow the last ones: nil for old ones, true where the decoder starts again.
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

/// The sound of what the other Mac streams (main's kind 43), played on this Mac while Play Sound is on in the menu. The Mac
/// must have Send Audio on. Nothing of the sound system is opened before a stream's first format. The work is off the
/// network queue, and sound that waited a quarter second is dropped, so it never lags the picture.
final class AudioPlayer {
    static let defaultsKey = "SillClient.playSound"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    private let work = DispatchQueue(label: "sill.viewer.audio", qos: .userInitiated)
    private var sequence = SoundSequence()
    private var decoder: AudioDecoder?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var generation = 0
    private var queued = 0
    private var prime = 0
    private var trim = 0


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
                for packet in batch.packets {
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
