import CryptoKit
import Foundation
import Network
import StreamProtocol

/// A Mac to connect to: on this network, or paired with and reached by its address.
struct FoundMac: Identifiable {
    var id: String
    var name: String
    var macID: String?
    /// How it is reached, or what is in the way: nil for a paired Mac here.
    var word: String?
    fileprivate var endpoint: NWEndpoint?
    fileprivate var door = HomeDoorTXT.Door.plain
}

/// A Mac on this network that asks for its code first.
struct HomeAsk {
    var name: String
    fileprivate var endpoint: NWEndpoint
}

enum Pairing {
    case idle, working(String), paired(String), failed(String)
}

extension StreamClient {
    // MARK: Finding

    func startBrowsing() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sill._tcp", domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.found = Array(results)
            self?.listMacs()
        }
        browser.start(queue: .main)
        self.browser = browser
        listMacs()
    }

    func listMacs() {
        let here = found.compactMap { result -> FoundMac? in
            guard case .service(let name, _, _, _) = result.endpoint else { return nil }
            var door = HomeDoorTXT.Door.plain
            if case .bonjour(let record) = result.metadata { door = HomeDoorTXT.door(record) }
            // The name only finds the saved Mac; its key, pinned, is what proves it.
            let saved = savedMacs.first { $0.name == name }
            let word = saved == nil && door == .pairingRequired ? "Not paired" : nil
            return FoundMac(id: "here \(name)", name: name, macID: saved?.macID, word: word, endpoint: result.endpoint, door: door)
        }
        let away = savedMacs.filter { mac in !here.contains { $0.macID == mac.macID } }
            .map { FoundMac(id: $0.macID, name: $0.name, macID: $0.macID, word: "Remote") }
        macs = here.sorted { $0.name < $1.name } + away.sorted { $0.name < $1.name }
    }

    func connect(to mac: FoundMac) {
        homeAsk = nil
        if let id = mac.macID { return connectRemotely(id) }
        guard let endpoint = mac.endpoint else { return }
        switch mac.door {
        case .pairingRequired:
            pairing = .idle
            homeAsk = HomeAsk(name: mac.name, endpoint: endpoint)
        case .open: connect(DialPlan(name: mac.name, endpoints: [endpoint], trust: .anyKey))
        case .plain: connect(DialPlan(name: mac.name, endpoints: [endpoint], trust: .plain))
        }
    }

    /// A paired Mac, wherever it is: on this network first if it is there, then the addresses it gave.
    func connectRemotely(_ macID: String) {
        guard let mac = savedMacs.first(where: { $0.macID == macID }) else { return }
        let here = macs.filter { $0.macID == macID }.compactMap(\.endpoint)
        let there = mac.addresses.compactMap { Self.endpoint($0.host, $0.port ?? mac.port) }
        connect(DialPlan(name: mac.name, macID: macID, endpoints: here + there, trust: .pinned(mac.pin)))
    }

    func reconnectAtLaunch(_ macID: String) -> Bool {
        guard savedMacs.contains(where: { $0.macID == macID }), DeviceIdentity.existing() != nil else { return false }
        connectRemotely(macID)
        return true
    }

    func forget(_ macID: String) {
        if session?.macID == macID { disconnect() }
        savedMacs.removeAll { $0.macID == macID }
    }

    /// The Mac's own word on where it is, after a session starts: what a later dial from elsewhere uses.
    func learned(_ info: MacInfo) {
        guard let i = savedMacs.firstIndex(where: { $0.macID == info.macID }), session?.macID == info.macID else { return }
        var mac = savedMacs[i]
        mac.name = info.name
        if info.remoteAccess, !info.addresses.isEmpty {
            mac.port = info.remotePort
            mac.addresses = info.addresses + mac.addresses.filter { old in !info.addresses.contains { $0.host == old.host } }.prefix(3)
        }
        if mac != savedMacs[i] { savedMacs[i] = mac }
    }

    private static func endpoint(_ host: String, _ port: Int) -> NWEndpoint? {
        UInt16(exactly: port).flatMap(NWEndpoint.Port.init(rawValue:)).map { .hostPort(host: NWEndpoint.Host(host), port: $0) }
    }

    // MARK: Pairing

    func pairHome(code: String) {
        guard let ask = homeAsk, let code = checked(code) else { return }
        pair(name: ask.name, [ask.endpoint], pin: nil, method: PairRequest.code, addresses: [], port: 7455) {
            PairingProof.codeKey(code: code, macFingerprint: $0)
        }
    }

    /// An address and a code, as typed.
    func pairTyped(code: String, address: String) {
        guard let code = checked(code) else { return }
        guard case .success(let typed) = AddressParser.parse(address), let endpoint = Self.endpoint(typed.host, typed.port ?? 7455) else {
            pairing = .failed("That address is not one Sill can use.")
            return
        }
        let saved = MacAddress(host: typed.host, port: typed.port, kind: typed.kind.rawValue, via: MacAddress.vpn)
        pair(name: typed.host, [endpoint], pin: nil, method: PairRequest.code, addresses: [saved], port: typed.port ?? 7455) {
            PairingProof.codeKey(code: code, macFingerprint: $0)
        }
    }

    func pair(_ link: PairLink) {
        pendingLink = nil
        let addresses = link.addresses.map { MacAddress(host: $0.host, port: $0.port, kind: $0.kind.rawValue, via: MacAddress.vpn) }
        pair(name: link.name, link.addresses.compactMap { Self.endpoint($0.host, $0.port ?? link.port) }, pin: link.fingerprint,
             method: PairRequest.qr, addresses: addresses, port: link.port) { _ in PairingProof.qrKey(secret: link.secret) }
    }

    /// A link opened from Messages or a browser: asked about first, in the connect window.
    func handleOpenURL(_ url: URL) {
        if case .success(let link) = PairLink.parse(url.absoluteString) { pendingLink = link } else { pairing = .failed("That is not a Sill pairing link.") }
    }

    func cancelPairing() {
        pairingLink?.cancel()
        pairingLink = nil
        pairing = .idle
    }

    /// A typo is found here, before it uses up one of the Mac's tries.
    private func checked(_ code: String) -> String? {
        switch PairingCode.check(code) {
        case .success(let digits): return digits
        case .failure(.length): pairing = .failed("The code has 12 digits.")
        case .failure(.typo): pairing = .failed("That code has a typing mistake.")
        }
        return nil
    }

    /// One pairing, at the first of the endpoints that answers: this Mac proves it knows the code, the other Mac proves it
    /// too, each bound to both keys, and only then is the other Mac's key kept and its session opened.
    private func pair(name: String, _ endpoints: [NWEndpoint], pin: Data?, method: String, addresses: [MacAddress], port: Int,
                      key: @escaping (Data) -> SymmetricKey?) {
        pairingLink?.cancel()
        guard let identity = DeviceIdentity.loadOrCreate() else {
            pairing = .failed("This Mac’s key could not be saved in the Keychain.")
            return
        }
        guard let first = endpoints.first else {
            pairing = .failed("\(name) did not answer.")
            return
        }
        pairing = .working("Pairing with \(name)…")
        let link = SessionLink(to: first, trust: pin.map { .pinned($0) } ?? .anyKey, identity: identity, alpn: RemoteTLS.pairingALPN, queue: queue)
        pairingLink = link
        func finish(_ work: @escaping (StreamClient) -> Void) {
            link.onEnd = nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pairingLink === link else { return }
                link.cancel()
                self.pairingLink = nil
                work(self)
            }
        }
        link.onEnd = { why in
            finish {
                if case .lost = why, endpoints.count > 1 {
                    return $0.pair(name: name, Array(endpoints.dropFirst()), pin: pin, method: method, addresses: addresses, port: port, key: key)
                }
                $0.pairing = .failed(why == .lost ? "\(name) did not answer on port \(port). If its Sill shows another port, add it to the address, as in name:7548."
                                                  : "\(name) did not accept the pairing.")
            }
        }
        link.start { link in
            guard let peer = link.peerKey, let secret = key(peer) else { return finish { $0.pairing = .failed("\(name) cannot pair.") } }
            link.onMessage = { header, data in
                guard header.kind == .pairResult, let result = Wire.decode(PairResult.self, from: data) else { return }
                guard result.ok, let proof = result.proof.flatMap(Base64URL.decode),
                      PairingProof.isValidMacProof(proof, key: secret, macFingerprint: peer, deviceFingerprint: identity.fingerprint) else {
                    return finish { $0.pairing = .failed(result.message ?? "That code did not work. Ask \(name) for a new one.") }
                }
                let mac = SavedMac(macID: MacID.make(fingerprint: peer), name: result.name ?? name, pin: peer, addresses: addresses, port: port)
                finish {
                    $0.homeAsk = nil
                    $0.pairing = .paired(mac.name)
                    $0.savedMacs = $0.savedMacs.filter { $0.macID != mac.macID } + [mac]
                    // The door that just answered first, then whatever else is known.
                    $0.connect(DialPlan(name: mac.name, macID: mac.macID, endpoints: [first] + addresses.compactMap { Self.endpoint($0.host, $0.port ?? port) },
                                        trust: .pinned(peer)))
                }
            }
            let proof = PairingProof.deviceProof(key: secret, deviceFingerprint: identity.fingerprint, macFingerprint: peer)
            link.send(.pairRequest, Wire.encode(PairRequest(method: method, proof: Base64URL.encode(proof),
                                                            name: Host.current().localizedName ?? "Mac", model: "Mac")))
        }
    }
}
