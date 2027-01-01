import AppKit
import StreamProtocol
import MacViewerKit

/// Discovery only fills a form. The pairing exchange and existing key pin are
/// authoritative. Never save pairing links, TXT records, or codes in Recents.
@MainActor
final class MacDirectory: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    struct Row: Codable, Equatable {
        let host: String
        let port: UInt16
        var label: String { "\(host) · \(port)" }
    }
    struct Offer {
        let row: Row
        let name: String
        let version: String?
        let build: String?

        init?(host: String, txt: Data, name: String = "") {
            // A valueless Bonjour flag can be NSNull despite the Swift signature.
            let fields = NetService.dictionary(fromTXTRecord: txt) as NSDictionary
            func value(_ key: String) -> String? {
                (fields[key] as? Data).flatMap { String(data: $0, encoding: .utf8) }
            }
            // The advertised listener itself may be home-only.
            let hostname = host.hasSuffix(".") ? String(host.dropLast()) : host
            guard let port = value("nativeport"), let address = Destination(host: hostname, port: port) else { return nil }
            row = Row(host: address.host, port: address.port)
            self.name = SafeText.label(name, limit: 36)
            version = VersionTXT.shown(value(VersionTXT.key))
            build = value("nativebuild").flatMap { number in
                (1...9).contains(number.count) && number.allSatisfy { $0.isASCII && $0.isNumber } ? number : nil
            }
        }
    }

    private let store: PairingStore
    private let defaults: UserDefaults
    let picker = NSPopUpButton(frame: .zero, pullsDown: true)
    let wireless = NSButton(checkboxWithTitle: "직접 무선 포함", target: nil, action: nil)
    var choose: ((Row) -> Void)?
    private var browser: NetServiceBrowser?
    private var pending: [NetService] = []
    private var found = [ObjectIdentifier: Offer]()
    private let key = "NativeRecentMacs"
    private var recent: [Row] {
        get {
            guard let data = defaults.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Row].self, from: data)) ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
    static func rows(recent: [Row], found: [Row]) -> [Row] {
        var seen = Set<String>()
        return (recent + found.sorted { $0.label < $1.label }).filter {
            !$0.host.isEmpty && $0.port > 0 && seen.insert($0.label.lowercased()).inserted
        }
    }
    init(store: PairingStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        super.init()
        picker.target = self
        picker.action = #selector(selected)
        wireless.target = self
        wireless.action = #selector(reload)
        refresh()
    }
    var direct: Bool { wireless.state == .on }
    func remember(_ address: Destination) {
        recent = Array(Self.rows(recent: [Row(host: address.host, port: address.port)] + recent, found: []).prefix(10))
    }
    func forget(_ address: Destination) throws {
        try store.forget(address)
        recent = recent.filter { $0.port != address.port || $0.host.lowercased() != address.host.lowercased() }
        refresh()
    }
    @objc private func selected() {
        guard let item = picker.selectedItem else { return }
        if item.tag == -1 { recent = []; refresh(); return }
        if let row = item.representedObject as? Row { choose?(row) }
    }
    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        pending.forEach { $0.delegate = nil; $0.stop() }
        pending.removeAll()
        found.removeAll()
    }
    @objc func reload() {
        stop()
        refresh()
        let search = NetServiceBrowser()
        browser = search
        search.delegate = self
        search.includesPeerToPeer = direct
        search.searchForServices(ofType: "_sill._tcp.", inDomain: "local.")
    }
    private func refresh() { render(Array(found.values)) }

    func render(_ offers: [Offer]) {
        picker.removeAllItems()
        picker.addItem(withTitle: "최근 연결 및 주변 Mac")
        let saved = recent
        for row in Self.rows(recent: saved, found: offers.map(\.row)) {
            guard let address = Destination(host: row.host, port: String(row.port)) else { continue }
            let offer = offers.first { $0.row.label.lowercased() == row.label.lowercased() }
            let status: String
            switch store.presence(address) {
            case .stored: status = "페어링 저장됨"
            case .absent: status = "저장된 페어링 없음"
            case .unknown: status = "페어링 확인 불가"
            }
            var parts = [saved.contains(row) ? "최근" : "주변", row.label]
            if let name = offer?.name, !name.isEmpty { parts.insert(name, at: 1) }
            if let version = offer?.version { parts.append(version) }
            if let build = offer?.build { parts.append("빌드 " + build) }
            parts.append(status)
            picker.addItem(withTitle: parts.joined(separator: " · "))
            picker.lastItem?.representedObject = row
        }
        if !saved.isEmpty {
            picker.addItem(withTitle: "최근 목록 지우기")
            picker.lastItem?.tag = -1
        }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        pending.append(service)
        service.includesPeerToPeer = direct
        service.delegate = self
        service.resolve(withTimeout: 6)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        for item in pending where item == service {
            found[ObjectIdentifier(item)] = nil
            item.delegate = nil
            item.stop()
        }
        pending.removeAll { $0 == service }
        refresh()
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard pending.contains(where: { $0 === sender }), let host = sender.hostName,
              let txt = sender.txtRecordData(), let offer = Offer(host: host, txt: txt, name: sender.name) else { return }
        found[ObjectIdentifier(sender)] = offer
        refresh()
    }
}
