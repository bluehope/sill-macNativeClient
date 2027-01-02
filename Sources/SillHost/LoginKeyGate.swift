import Foundation

/// A device's keys at this Mac's lock screen, one at a time and at least 5 ms apart: a password typed fast lost letters there.
/// The next message of that connection is read once its key is delivered. Nothing typed is kept.
@MainActor
final class LoginKeyGate {
    nonisolated init() {}
    static let gap: UInt64 = 5_000_000
    private var earliest: UInt64 = 0
    func deliver(while valid: () -> Bool, handle: () async -> Void) async {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= earliest { break }
            do { try await Task.sleep(nanoseconds: earliest - now) } catch { return }
        }
        guard !Task.isCancelled, valid() else { return }
        await handle()
        earliest = DispatchTime.now().uptimeNanoseconds + Self.gap
    }
}
