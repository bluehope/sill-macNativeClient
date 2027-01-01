#if DEBUG
import AppKit
import Network
import Security
import StreamProtocol
@testable import MacClient
import XCTest

/// Today's host and the Mac viewer's own session code on loopback. The host is synthetic: made-up displays, the software
/// encoder, no real screen, input or clipboard. The device key is made in memory, and the saved Macs are put back after.
final class HostTests: XCTestCase {
    private final class Host {
        let process = Process()
        private let log = Pipe(), lock = NSLock()
        private var said = ""
        var output: String { lock.lock(); defer { lock.unlock() }; return said }

        init(_ path: String, _ extra: [String], directory: URL) throws {
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["--synthetic", "--no-clipboard", "--no-files"] + extra
            process.environment = ["PATH": "/usr/bin:/bin", "SILL_TEST_LOOPBACK": "1", "SILL_TEST_SOFTWARE_ENCODER": "1",
                                   "SILL_TEST_NO_ROUTER": "1", "SILL_TEST_NO_SCREEN": "1", "SILL_TEST_LOCK_IGNORE_MAC": "1",
                                   "SILL_TEST_INPUT_LOG": "1", "SILL_TEST_REMOTE_DIR": directory.path,
                                   "SILL_TEST_DISPLAYS": "Left:480x300@1:60:0,0;Right:480x300@1:60:480,0"]
            process.standardOutput = log
            process.standardError = log
            log.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let text = String(decoding: handle.availableData, as: UTF8.self)
                guard let self else { return }
                self.lock.lock(); self.said += text; self.lock.unlock()
            }
            try process.run()
        }

        func stop() {
            process.terminate()
            process.waitUntilExit()
            log.fileHandleForReading.readabilityHandler = nil
        }

        /// The plain door takes any free port and only advertises it, so ask macOS.
        func port() throws -> UInt16 {
            let lsof = Process(), out = Pipe()
            lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            lsof.arguments = ["-nP", "-a", "-p", String(process.processIdentifier), "-iTCP", "-sTCP:LISTEN", "-Fn"]
            lsof.standardOutput = out
            try lsof.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            lsof.waitUntilExit()
            return try XCTUnwrap(text.split(separator: "\n").compactMap { $0.split(separator: ":").last.flatMap { UInt16($0) } }.first)
        }
    }

    private var host: Host?
    private var directory = FileManager.default.temporaryDirectory
    private var savedMacs: Any?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        savedMacs = UserDefaults.standard.object(forKey: "SillClient.savedMacs")
        UserDefaults.standard.removeObject(forKey: "SillClient.savedMacs")
        let made = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256] as CFDictionary, nil)
        DeviceIdentity.useForTest(RemoteIdentity(privateKey: try XCTUnwrap(made)))
    }

    override func tearDown() {
        host?.stop()
        DeviceIdentity.useForTest(nil)
        UserDefaults.standard.set(savedMacs, forKey: "SillClient.savedMacs")
        try? FileManager.default.removeItem(at: directory)
    }

    private func start(_ extra: [String] = []) throws -> Host {
        guard let path = ProcessInfo.processInfo.environment["SILL_VIEWER_TEST_HOST"] else { throw XCTSkip("Set SILL_VIEWER_TEST_HOST") }
        let host = try Host(path, extra, directory: directory)
        self.host = host
        wait("the host runs") { host.output.contains("Nothing is streaming yet") }
        return host
    }

    private func wait(_ what: String, _ seconds: TimeInterval = 15, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(done(), what)
    }

    /// Shows the Desktop, waits for pictures, presses the space bar and a mouse's five buttons.
    private func use(_ client: StreamClient, _ host: Host) {
        let lock = NSLock()
        var frames = 0, keys = 0
        client.onFrame = { _, key in lock.lock(); frames += 1; if key { keys += 1 }; lock.unlock() }
        wait("connected") { client.connected }
        wait("a window list") { !client.macName.isEmpty }
        client.select(.desktop)
        wait("the Desktop") { client.active == .desktop }
        wait("pictures") { lock.lock(); defer { lock.unlock() }; return keys > 0 && frames > 10 }
        // Main's desktopDisplay is a stop's number. It must not be read as a display's ID.
        XCTAssertNil(client.desktopDisplay)
        client.sendInput(.key(hidUsage: 0x2c, down: true, modifiers: 0))
        client.sendInput(.key(hidUsage: 0x2c, down: false, modifiers: 0))
        wait("the key") { host.output.contains("key 49 down") && host.output.contains("key 49 up") }
        XCTAssertTrue(client.hostMiddleButton && client.hostSideButtons)
        for button in AuxiliaryMouseButton.allCases {
            client.sendInput(.pointer(button.down, x: 0.5, y: 0.5))
            client.sendInput(.pointer(button.up, x: 0.5, y: 0.5))
        }
        wait("the middle and side buttons") { host.output.components(separatedBy: "auxiliary mouse up").count == 4 }
        print("viewer test: \(frames) frames")
    }

    @MainActor
    func testThePlainDoor() throws {
        let host = try start()
        let client = StreamClient()
        defer { client.disconnect() }
        client.connect(.init(name: "Fixture", endpoints: [Self.local(try host.port())], trust: .plain))
        use(client, host)
    }

    private static func local(_ port: UInt16) -> NWEndpoint { .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }

    /// The remote door's port and the code the host prints.
    private func code(of host: Host) throws -> (port: String, digits: String) {
        let pattern = try NSRegularExpression(pattern: #"on port (\d+) .*Pair with ([0-9 ]+) or "#)
        func match() -> NSTextCheckingResult? {
            let text = host.output
            return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        }
        wait("a code") { match() != nil }
        let text = host.output as NSString, found = try XCTUnwrap(match())
        return (text.substring(with: found.range(at: 1)), text.substring(with: found.range(at: 2)).filter(\.isNumber))
    }

    /// The typed code over TLS, the session it opens, the same Mac again after its host restarted, and another Mac at its address.
    @MainActor
    func testPairingReconnectingAndAnotherMac() throws {
        let host = try start(["--pairing", "--remote"])
        let (port, digits) = try code(of: host)
        let client = StreamClient()
        defer { client.disconnect() }
        client.pairTyped(code: digits, address: "127.0.0.1:\(port)")
        wait("paired") { client.savedMacs.count == 1 }
        use(client, host)
        let id = try XCTUnwrap(client.savedMacs.first?.macID)
        XCTAssertEqual(client.session?.macID, id)

        host.stop()
        wait("the loss") { !client.connected }
        XCTAssertTrue(client.windows.isEmpty && client.active == .none)
        let again = try start(["--pairing", "--remote=\(port)"])
        wait("connected again by itself", 25) { client.connected }
        use(client, again)

        // The same address with another key: refused, and not tried again.
        client.disconnect()
        client.savedMacs[0].pin = Data(repeating: 7, count: 32)
        client.connectRemotely(id)
        wait("the other Mac is refused") { client.status.hasPrefix("Another Mac answered") }
        XCTAssertFalse(client.connected)
    }

    func testAMistypedCodeStaysHere() {
        let client = StreamClient()
        client.pairTyped(code: "123", address: "127.0.0.1:1")
        guard case .failed = client.pairing else { return XCTFail("a short code was sent") }
        XCTAssertNil(client.pairingLink)
    }
}
#endif
