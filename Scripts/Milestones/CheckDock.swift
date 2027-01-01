import Foundation

/// Exercise the packaged template without activating NSWorkspace or touching the real Dock.
@main
enum CheckDock {
    enum Failure: Error { case template, metadata, signature, cleanup }
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.template }
        let viewer = URL(fileURLWithPath: CommandLine.arguments[1])
        let template = viewer.appendingPathComponent("Contents/Helpers/SillDockProxy.app")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }
        guard let viewerID = Bundle(url: viewer)?.bundleIdentifier,
              Bundle(url: template)?.bundleIdentifier == viewerID + ".dock" else { throw Failure.template }
        func make(_ id: String, _ name: String) throws -> URL {
            guard let copy = DockProxies.make(app: id, name: name, template: template, root: tmp),
                  copy.deletingLastPathComponent().lastPathComponent == DockProxies.slug(id),
                  copy.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == tmp.standardizedFileURL,
                  let info = Bundle(url: copy)?.infoDictionary,
                  info["CFBundleIdentifier"] as? String == viewerID + ".dock." + DockProxies.slug(id),
                  info["SillRemoteApp"] as? String == id, info["CFBundleDisplayName"] as? String == name else {
                throw Failure.metadata
            }
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            check.arguments = ["--verify", "--strict", "--deep", copy.path]
            try check.run()
            check.waitUntilExit()
            guard check.terminationStatus == 0 else { throw Failure.signature }
            return copy
        }
        let first = try make("fixture.a", "Sample / 1")
        let second = try make("fixture.b", "Sample / 1")
        let same = try make("fixture.a", "Sample / 1")
        let renamed = try make("fixture.a", "Sample: 2")
        guard first == same, first != second, first != renamed, !fm.fileExists(atPath: first.path),
              fm.fileExists(atPath: second.path) else { throw Failure.cleanup }
        print("PASS packaged Dock helper, distinct apps, repeated copy, rename, signature, cleanup")
    }
}
