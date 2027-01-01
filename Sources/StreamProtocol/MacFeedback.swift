import Foundation

/// Renderer deltas measured locally. Frame ACK remains the sample-admission clock.
public struct RenderCounters: Equatable, Sendable {
    public let frames: Int
    public let dropped: Int
    public let corrupt: Int
    public let delay: Double
    public init(frames: Int, dropped: Int, corrupt: Int, delay: Double) {
        self.frames = frames
        self.dropped = dropped
        self.corrupt = corrupt
        self.delay = delay
    }
}

public struct RenderReport: Codable, Equatable, Sendable {
    public let frames: Int
    public let dropped: Int
    public let corrupt: Int
    public let delayMS: Double
    public var valid: Bool {
        (1...1000).contains(frames) && (0...frames).contains(dropped) && (0...frames).contains(corrupt)
            && (0...60000).contains(delayMS)
    }
    public init?(previous: RenderCounters, current: RenderCounters) {
        guard previous.frames >= 0, previous.dropped >= 0, previous.corrupt >= 0,
              current.frames > previous.frames, current.dropped >= previous.dropped,
              current.corrupt >= previous.corrupt, current.delay >= previous.delay else { return nil }
        frames = current.frames - previous.frames
        dropped = current.dropped - previous.dropped
        corrupt = current.corrupt - previous.corrupt
        delayMS = 1000 * (current.delay - previous.delay) / Double(frames)
        guard valid else { return nil }
    }
}
