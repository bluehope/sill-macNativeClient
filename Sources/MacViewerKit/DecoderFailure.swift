import AVFoundation
import VideoToolbox
import StreamProtocol

/// One watch belongs to one renderer configuration. The callback can run on
/// any thread. Only the stream queue may decide to change the negotiated color.
final class DecoderFailure {
    let mode: StudioColor
    private let lock = NSLock()
    private var unsupported = false
    private var observer: NSObjectProtocol?

    init?(renderer: AVSampleBufferVideoRenderer, config: Data) {
        guard let mode = ParameterSets(encoded: config).flatMap(StudioColor.inspect), mode != .c420 else { return nil }
        self.mode = mode
        observer = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification, object: renderer, queue: nil
        ) { [weak self] notice in
            self?.record(notice.userInfo?[AVSampleBufferVideoRenderer.didFailToDecodeNotificationErrorKey] as? NSError)
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    static func isUnsupported(_ error: NSError?) -> Bool {
        var current = error
        // DecodeFailed may wrap a specific VideoToolbox error. Never treat
        // corrupt input, a busy decoder or a generic failure as incompatibility.
        for _ in 0..<4 {
            guard let e = current else { break }
            if e.domain == AVFoundationErrorDomain,
               e.code == AVError.Code.formatUnsupported.rawValue || e.code == AVError.Code.decoderNotFound.rawValue {
                return true
            }
            if e.domain == NSOSStatusErrorDomain && e.code == Int(kVTVideoDecoderUnsupportedDataFormatErr) { return true }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    func record(_ error: NSError?) {
        if Self.isUnsupported(error) { lock.withLock { unsupported = true } }
    }

    func take() -> StudioColor? {
        lock.withLock {
            defer { unsupported = false }
            return unsupported ? mode : nil
        }
    }
}
