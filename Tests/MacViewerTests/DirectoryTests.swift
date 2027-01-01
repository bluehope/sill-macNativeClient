import AppKit
import XCTest
@testable import MacViewerKit
@testable import SillViewer

final class DirectoryTests: XCTestCase {
    @MainActor
    func testExplicitRemotePortAndUntrustedMetadata() throws {
        func offer(_ txt: [String: String]) -> MacDirectory.Offer? {
            MacDirectory.Offer(host: "studio.local.",
                txt: NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) }))
        }
        for value in ["", "0", "65536", "-1", "74 92"] {
            XCTAssertNil(offer(["nativeport": value]))
        }
        XCTAssertNil(offer(["p": "1", "v": "0.7.1"]))
        let row = try XCTUnwrap(offer(["nativeport": "7492", "v": "saved", "nativebuild": "other"]))
        XCTAssertEqual(row.row.host, "studio.local")
        XCTAssertNil(row.version)
        XCTAssertNil(row.build)
    }

    @MainActor
    func testForgetAndRediscoverOneEndpoint() throws {
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let store = PairingStore(memoryOnly: true)
        let directory = MacDirectory(store: store, defaults: defaults)
        let a = try XCTUnwrap(Destination(host: "Studio.local", port: "7492"))
        let b = try XCTUnwrap(Destination(host: "studio.local", port: "7470"))
        let record = PairingRecord(deviceKey: Data([1]), hostPin: Data([2]))
        for address in [a, b] {
            try store.save(record, for: address)
            directory.remember(address)
        }
        let offer = try XCTUnwrap(MacDirectory.Offer(host: "studio.local.", txt: NetService.data(
            fromTXTRecord: ["nativeport": Data("7492".utf8), "nativebuild": Data("311".utf8),
                            "v": Data("0.7.1".utf8), "p": Data("0".utf8)]), name: "Studio\nTest"))
        XCTAssertEqual(offer.name, "Studio Test")
        directory.render([offer, offer])
        let titles = directory.picker.itemTitles
        XCTAssertEqual(titles.filter { $0.contains("7492") }.count, 1)
        XCTAssertTrue(titles.contains { $0.contains("7492 · 0.7.1 · 빌드 311 · 페어링 저장됨") })
        let manual = try XCTUnwrap(Destination(host: "studio.local", port: "7492"))
        try directory.forget(manual)
        XCTAssertNil(try store.read(a))
        XCTAssertEqual(try store.read(b)?.hostPin, record.hostPin)
        let fresh = MacDirectory(store: store, defaults: defaults)
        XCTAssertFalse(fresh.picker.itemTitles.contains { $0.contains("7492") })
        fresh.render([offer])
        XCTAssertTrue(fresh.picker.itemTitles.contains { $0.contains("주변 · Studio Test · studio.local · 7492") && $0.contains("저장된 페어링 없음") })
        XCTAssertTrue(fresh.picker.itemTitles.contains { $0.contains("7470 · 페어링 저장됨") })
    }
}
