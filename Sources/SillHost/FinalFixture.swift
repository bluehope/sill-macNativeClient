#if SILL_FINAL_FIXTURE
import Foundation

/// Local paired lab only, used exclusively on the isolated server queue.
enum FinalFixture {
    static let fault = ProcessInfo.processInfo.environment["SILL_LAB_FINAL_LOSS"] == "1"
    static let knobs = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/SillFit7478")
    static func take(_ name: String) -> Bool {
        guard fault else { return false }
        let url = knobs.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            print("FitLab", name, ProcessInfo.processInfo.systemUptime)
            return true
        } catch { return false }
    }
}
#endif
