import Foundation

/// Per-connection reply permissions. Existing viewers opt into text and surfaces
/// with their requests. Only the unsolicited drag offer needs a new hello field.
/// Pairing, lock and input permissions remain the responsibility of the session.
public struct MacReplies {
    private var text = false
    private var references = false
    private var surfaces = false
    private var drag = false

    public init() {}

    public mutating func register(_ hello: Hello) {
        drag = hello.macFileDrag == true && (hello.files ?? 0) >= FilePolicy.deviceTakes
    }

    public mutating func observe(_ kind: StreamMessageKind, payload: Data) {
        switch kind {
        case .viewport:
            guard let view = Wire.decode(Viewport.self, from: payload) else { return }
            text = view.macHEVC == StudioColor.c444.rawValue && view.macText == true
            references = text && view.macCache == true
        case .macSurfaces:
            // A single spec requests a repair. Only the list changes subscriptions.
            guard payload.count <= 8192, let list = Wire.decode([MacSurface].self, from: payload),
                  list.isEmpty || MacSurface.valid(list) else { return }
            surfaces = !list.isEmpty
        default: break
        }
    }

    public func allows(_ kind: StreamMessageKind) -> Bool {
        switch kind {
        case .macText: text
        case .macTextRef: references
        case .macSurfaces, .macSurfaceFrame: surfaces
        case .macFileDrag: drag
        // Progress is answered inline, never queued as an unsolicited message.
        case .macProgress, .macReceipt, .macSurfaceInput, .macQoE, .macTextMiss: false
        default: true
        }
    }

    public static func answerProgress(_ query: Data, unlocked: Bool, elapsed: Double) -> Bool {
        unlocked && elapsed >= 0.4 && (query.isEmpty || query == MacQueueStatus.query)
    }
}

extension WindowList {
    /// Final check on the Viewer queue, including late asynchronous callbacks.
    public func acceptsMacRequest(_ kind: StreamMessageKind, version: Int) -> Bool {
        switch kind {
        case .macReceipt: return macVideoLab == version
        case .macProgress: return macProgress == true
        case .macSurfaces, .macSurfaceInput: return macSurfaces == true
        case .macTextMiss: return macVideoLab == version && macFeedback == true
        case .macQoE:
            return macVideoLab == version && macFeedback == true && macQoEObservation == true
                && locked != true && offConsole != true
        case .macFileDrag: return macFileDrag == true
        default: return false
        }
    }
}

/// Only attached to a solicited progress reply. Both values refer to this
/// connection at the time of the reply, not to an individual video frame.
public struct MacQueueStatus: Equatable, Sendable {
    public static let query = Data([1])
    public let pendingBytes: UInt32
    public let stalledMS: UInt32

    public init(bytes: Int, sinceProgress: TimeInterval) {
        pendingBytes = UInt32(clamping: bytes)
        stalledMS = pendingBytes == 0 || !sinceProgress.isFinite ? 0 :
            UInt32(min(Double(UInt32.max), max(0, sinceProgress * 1000)))
    }

    public func append(to data: inout Data) {
        withUnsafeBytes(of: pendingBytes.bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: stalledMS.bigEndian) { data.append(contentsOf: $0) }
    }

    public init?(reply: Data) {
        guard reply.count == 24 else { return nil }
        pendingBytes = reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).bigEndian }
        stalledMS = reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self).bigEndian }
    }
}
