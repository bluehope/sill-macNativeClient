import AVFoundation
import StreamProtocol

/// Enqueue on the transport queue. Format changes reuse the same renderer.
/// Only a new keyframe may restart decoding after a format change or a discarded delta.
package final class VideoSink {
    // Test-only sample observer. No second decoder is created by the app.
    var inspectKeyframe: ((CMSampleBuffer) -> Void)?
    private var renderer: AVSampleBufferVideoRenderer
    private let replacement: (() -> AVSampleBufferVideoRenderer)?
    private var format: CMVideoFormatDescription?
    private var configuration: Data?
    private var awaitingKey = true
    private var failure: DecoderFailure?

    func takeUnsupportedColor() -> StudioColor? {
        if renderer.status == .failed { failure?.record(renderer.error as NSError?) }
        return failure?.take()
    }

    // A decoder reset within the same presentation must still let a held key
    // or mouse button be released. Only a new presentation needs a fresh frame.
    private(set) var hasSubmittedFrame = false

    package init(renderer: AVSampleBufferVideoRenderer,
                 replacement: (() -> AVSampleBufferVideoRenderer)? = nil) {
        self.renderer = renderer
        self.replacement = replacement
    }

    /// A flush can leave the old pixel buffer readable. Cross a session boundary
    /// with a fresh desktop renderer even when the next keyframe never arrives.
    func endPresentation() {
        hasSubmittedFrame = false
        reset()
        if let replacement { renderer = replacement() }
    }

    var needsKeyframe: Bool {
        awaitingKey || renderer.status == .failed || renderer.requiresFlushToResumeDecoding
    }

    var temporarilyFull: Bool {
        format != nil && !needsKeyframe && !renderer.isReadyForMoreMediaData
    }

    func metrics(_ reply: @escaping (RenderCounters?) -> Void) {
        guard #available(macOS 14.4, *) else { reply(nil); return }
        renderer.loadVideoPerformanceMetrics { metrics in
            reply(metrics.map { RenderCounters(frames: $0.totalNumberOfFrames, dropped: $0.numberOfDroppedFrames,
                corrupt: $0.numberOfCorruptedFrames, delay: $0.totalAccumulatedFrameDelay) })
        }
    }

    func reset() {
        awaitingKey = true
        failure = nil
        configuration = nil
        format = nil
        renderer.flush(removingDisplayedImage: true)
    }

    private static func description(_ data: Data) -> CMVideoFormatDescription? {
        guard let sets = ParameterSets(encoded: data),
              [1, 2, 4].contains(sets.nalUnitHeaderLength),
              (3...16).contains(sets.sets.count), sets.sets.allSatisfy({ $0.count >= 2 }) else { return nil }
        let buffers = sets.sets.map { $0 as NSData }
        let pointers = buffers.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }
        var candidate: CMVideoFormatDescription?
        let status = withExtendedLifetime(buffers) {
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                parameterSetSizes: buffers.map(\.length), nalUnitHeaderLength: Int32(sets.nalUnitHeaderLength),
                extensions: nil, formatDescriptionOut: &candidate)
        }
        return status == noErr ? candidate : nil
    }

    func configure(_ data: Data, expected: CGSize? = nil) -> CGSize? {
        // A late surface key may belong to a previous size. Do not flush
        // a good image or change the decoder until its format is validated.
        let changed = data != configuration
        guard let candidate = changed ? Self.description(data) : format else {
            if expected == nil { reset() }
            return nil
        }
        let size = CMVideoFormatDescriptionGetDimensions(candidate)
        guard size.width > 0, size.height > 0, size.width <= 16384, size.height <= 16384 else {
            if expected == nil { reset() }
            return nil
        }
        let dimensions = CGSize(width: Int(size.width), height: Int(size.height))
        if let expected, expected != dimensions { return nil }
        if changed {
            reset()
            configuration = data
            format = candidate
            failure = DecoderFailure(renderer: renderer, config: data)
        }
        return dimensions
    }

    @discardableResult
    func submit(_ data: Data, key: Bool) -> Bool {
        guard let format, !data.isEmpty else { awaitingKey = true; return false }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            failure?.record(renderer.error as NSError?)
            renderer.flush()
            awaitingKey = true
        }
        if awaitingKey && !key { return false }
        // AppKit may be resizing or the decoder may be saturated. Do not accumulate an
        // unbounded backlog of compressed pictures or pass on a broken reference chain.
        if !renderer.isReadyForMoreMediaData && !key {
            awaitingKey = true
            return false
        }
        guard let sample = Self.sample(data, format: format) else { awaitingKey = true; return false }
        if awaitingKey { renderer.flush() }
        if key { inspectKeyframe?(sample) }
        renderer.enqueue(sample)
        hasSubmittedFrame = true
        awaitingKey = false
        return true
    }

    static func sample(_ bytes: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var storage: CMBlockBuffer?
        var length = bytes.count
        guard length > 0, CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &storage
        ) == noErr, let storage, CMBlockBufferAssureBlockMemory(storage) == noErr else { return nil }
        let result = bytes.withUnsafeBytes { pointer -> OSStatus in
            guard let base = pointer.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: storage,
                                                 offsetIntoDestination: 0, dataLength: length)
        }
        guard result == noErr else { return nil }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: storage, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &length,
                                        sampleBufferOut: &sample) == noErr, let sample,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
              let first = attachments.first else { return nil }
        first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        return sample
    }
}
