import Foundation
import Security
import StreamProtocol

/// A Mac this one has paired with. The pin is its key's fingerprint; the addresses are where it said it can be reached.
struct SavedMac: Codable, Equatable {
    var macID: String
    var name: String
    var pin: Data
    var addresses: [MacAddress]
    var port: Int
}

enum SavedMacs {
    private static let key = "SillClient.savedMacs"

    static func load() -> [SavedMac] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedMac].self, from: $0) } ?? []
    }

    static func save(_ macs: [SavedMac]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(macs), forKey: key)
    }
}

/// This Mac's own key for pairing, a P-256 key kept in the Keychain and nowhere else: readable while this Mac is unlocked,
/// never synced. Made at the first pairing.
enum DeviceIdentity {
    private static let lock = NSLock()
    private static var cached: RemoteIdentity?

    private static var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "\(ViewerApp.id).device-key", kSecAttrAccount: "this Mac"]
    }

    static func existing() -> RemoteIdentity? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        var query = item
        query[kSecReturnData] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess, let raw = data as? Data,
              let key = RemoteKey.importPrivate(raw) else { return nil }
        cached = RemoteIdentity(privateKey: key)
        return cached
    }

    static func loadOrCreate() -> RemoteIdentity? {
        if let have = existing() { return have }
        lock.lock(); defer { lock.unlock() }
        guard let key = RemoteKey.generate(), let raw = RemoteKey.export(key), let identity = RemoteIdentity(privateKey: key) else { return nil }
        var add = item
        add[kSecValueData] = raw
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
        cached = identity
        return identity
    }

    #if DEBUG
    /// A test's own key, in memory: the Keychain is neither read nor written.
    static func useForTest(_ identity: RemoteIdentity?) { lock.lock(); cached = identity; lock.unlock() }
    #endif
}
