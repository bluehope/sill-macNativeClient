import Foundation
import StreamProtocol

/// A strict export schema: dimensions, durations, counts and fixed enums only.
/// Do not encode a WindowList, address, received message or arbitrary string.
package struct StreamDiagnostics: Encodable, Sendable {
    package enum Repair: String, Encodable, Sendable {
        case missingProgress, reselect, mediaReconnect, transportRetry, rendererNeedsKey, rejectedFrame
    }
    package var requestedWidth: Int?
    package var requestedHeight: Int?
    package var requestedColor: StudioColor?
    package var width: Int?
    package var height: Int?
    package var color: StudioColor?
    package var maxSubmissionGapMS: Int?
    package var maxDisplayGapMS: Int?
    package var sinceDisplayMS: Int?
    package var displayChanges = 0
    package var admitted = 0
    package var queueSupported = false
    package var pendingBytes: UInt32?
    package var noProgressMS: UInt32?
    package var recovery: Repair?
    package var renderer: RendererObservations?

    package init() {}

    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Totals for the current reporting interval and source. The renderer does not
/// expose a per-frame decode or composition timestamp for this playback path.
package struct RendererObservations: Encodable, Sendable {
    package private(set) var messages = 0
    package private(set) var wireBytes = 0
    package private(set) var latest: RenderReport?

    mutating func record(_ report: RenderReport, bytes: Int) {
        messages += 1
        wireBytes += bytes
        latest = report
    }
}

/// Confined to ViewerSession's stream queue. No per-frame history or pixel access.
final class DiagnosticMonitor {
    var value = StreamDiagnostics()
    private var lastSubmission: Double?
    private var lastDisplay: Double?
    private var previous: Int?
    private var lastReply: Double?
    var sampling = false

    func admitted(_ time: Double) {
        if let lastSubmission {
            value.maxSubmissionGapMS = max(value.maxSubmissionGapMS ?? 0, Self.ms(time - lastSubmission))
        }
        lastSubmission = time
        value.admitted += 1
    }

    // A display change is observed when the renderer's total less drops advances.
    // Sample times bound the gap approximately. No submission fallback for missing metrics.
    func observe(_ counters: RenderCounters?, at time: Double) {
        guard let counters, counters.frames >= counters.dropped else {
            previous = nil
            lastDisplay = nil
            return
        }
        let shown = counters.frames - counters.dropped
        defer { previous = shown }
        guard let previous, shown >= previous else { lastDisplay = nil; return }
        guard shown > previous else { return }
        if let lastDisplay {
            value.maxDisplayGapMS = max(value.maxDisplayGapMS ?? 0, Self.ms(time - lastDisplay))
        }
        lastDisplay = time
        value.displayChanges += 1
    }

    func report(_ status: MacQueueStatus, at time: Double) {
        value.pendingBytes = status.pendingBytes
        value.noProgressMS = status.stalledMS
        lastReply = time
    }

    func snapshot(at time: Double, supported: Bool) -> StreamDiagnostics {
        var result = value
        result.sinceDisplayMS = lastDisplay.map { Self.ms(time - $0) }
        result.queueSupported = supported
        if !supported || lastReply.map({ time - $0 > 3 }) != false {
            result.pendingBytes = nil
            result.noProgressMS = nil
        }
        return result
    }

    private static func ms(_ interval: Double) -> Int {
        Int((max(0, interval) * 1000).rounded())
    }
}
