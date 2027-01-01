import Foundation
import Security
import LocalAuthentication
import StreamProtocol

package struct Destination: Equatable {
    package let host: String
    package let port: UInt16
    var account: String { "[\(host.lowercased())]:\(port)" }

    package init?(host: String, port: String) {
        guard case .success(let parsed) = AddressParser.parse(host), parsed.port == nil,
              let port = UInt16(port), port > 0 else { return nil }
        self.host = parsed.host
        self.port = port
    }
}

// The private device key and the peer pin change together, only after proof verification.
// No existing iOS, host or experimental Viewer keychain items are read or updated.
struct PairingRecord: Codable {
    let deviceKey: Data
    let hostPin: Data
}

package final class PairingStore {
    private let memoryOnly: Bool
    private var records = [String: PairingRecord]()

    package init(memoryOnly: Bool = false) { self.memoryOnly = memoryOnly }

    private func query(_ address: Destination) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.bluehope.sill-native-7547.viewer.pair.v1",
         kSecAttrAccount as String: address.account]
    }

    package enum Presence { case stored, absent, unknown }

    // Discovery never requests secret bytes and must not trigger a Keychain prompt.
    package func presence(_ address: Destination) -> Presence {
        if memoryOnly { return records[address.account] == nil ? .absent : .stored }
        var request = query(address)
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        switch SecItemCopyMatching(request as CFDictionary, nil) {
        case errSecSuccess: return .stored
        case errSecItemNotFound: return .absent
        default: return .unknown
        }
    }

    package func forget(_ address: Destination) throws {
        if memoryOnly { records[address.account] = nil; return }
        let result = SecItemDelete(query(address) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure.keychain }
    }

    func read(_ address: Destination) throws -> PairingRecord? {
        if memoryOnly { return records[address.account] }
        var request = query(address)
        request[kSecReturnData as String] = true
        var data: CFTypeRef?
        let result = SecItemCopyMatching(request as CFDictionary, &data)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = data as? Data else { throw Failure.keychain }
        return try JSONDecoder().decode(PairingRecord.self, from: data)
    }

    func save(_ record: PairingRecord, for address: Destination) throws {
        if memoryOnly { records[address.account] = record; return }
        let values = [kSecValueData as String: try JSONEncoder().encode(record)]
        let selector = query(address)
        var item = selector.merging(values) { _, value in value }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let result = SecItemAdd(item as CFDictionary, nil)
        if result == errSecSuccess { return }
        guard result == errSecDuplicateItem,
              SecItemUpdate(selector as CFDictionary, values as CFDictionary) == errSecSuccess
        else { throw Failure.keychain }
    }
    enum Failure: Error { case keychain }
}
