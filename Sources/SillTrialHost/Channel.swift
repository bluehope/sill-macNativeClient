import Foundation
import Darwin

enum Action: Codable, Sendable {
    case pair, cancel, remove(String), screen, accessibility, clipboard, stop
}

struct Peer: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var detail: String
    var online: Bool
    var removable: Bool
}

struct Snapshot: Codable, Equatable, Sendable {
    var portBusy = false
    var ready = false
    var message = "시작 중"
    var address = ""
    var picture = ""
    var peers = [Peer]()
    var pin = ""
    var deadline = Date.distantPast
    var screen = false
    var input = false
    var canPost = false
    /// Copies made here reach the MacBook (macOS: Paste from Other Apps).
    var clipboard = false
    var needsInputPermission: Bool { ready && (!input || !canPost) }
    var statusLine: String {
        guard needsInputPermission else { return message }
        if online > 0 && !canPost { return "연결됨 · 원격 입력 권한 필요" }
        return message + " · 손쉬운 사용 확인"
    }
    var warning = ""
    var online: Int { peers.filter(\.online).count }
}

// Only the anonymous socket passed at launch carries control messages. Neither
// process observes log lines, binds an administration port or persists codes.
final class Channel: @unchecked Sendable {
    let file: FileHandle
    private let writes = DispatchQueue(label: "studio.control.out")
    init(_ file: FileHandle) {
        self.file = file
        var flag: Int32 = 1
        setsockopt(file.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag)))
    }
    func send<T: Encodable>(_ value: T) {
        guard var bytes = try? JSONEncoder().encode(value) else { close(); return }
        bytes.append(10)
        let payload = bytes
        writes.async { [self] in
            do { try file.write(contentsOf: payload) } catch { close() }
        }
    }
    func close() { shutdown(file.fileDescriptor, SHUT_RDWR) }
    func listen<T: Decodable & Sendable>(_ type: T.Type, _ consume: @escaping @MainActor @Sendable (T?) -> Void) {
        DispatchQueue.global(qos: .utility).async { [self] in
            defer {
                close()
                DispatchQueue.main.async { consume(nil) }
            }
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = chunk.withUnsafeMutableBytes {
                    Darwin.read(file.fileDescriptor, $0.baseAddress, $0.count)
                }
                if n == -1 && errno == EINTR { continue }
                guard n > 0 else { return }
                buffer.append(contentsOf: chunk.prefix(n))
                while let end = buffer.firstIndex(of: 10) {
                    guard let message = try? JSONDecoder().decode(type, from: buffer[..<end]) else { return }
                    buffer.removeSubrange(...end)
                    DispatchQueue.main.async { consume(message) }
                }
                if buffer.count > 262144 { return }
            }
        }
    }
}
