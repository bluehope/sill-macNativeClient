import Foundation

/// Per-connection physical key edges on the lock screen only. One read stays
/// outstanding until MainActor delivery completes. No characters are retained.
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
