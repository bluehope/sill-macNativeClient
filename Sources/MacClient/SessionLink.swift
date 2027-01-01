import Foundation
import Network
import StreamProtocol

/// One connection to a host, from the dial to its end: TLS pinned to the Mac's key, or the plain door of a Mac that asks
/// for no pairing. Everything runs on `queue`, and so do the callbacks. A link is used once; the next dial makes another.
final class SessionLink {
    enum Trust {
        case plain                 // a home door without TLS
        case pinned(Data)          // a paired Mac: only its key
        case anyKey                // an open home door over TLS
    }
    enum End: Error { case lost, refused, otherKey }

    let queue: DispatchQueue
    let endpoint: NWEndpoint
    var onMessage: ((StreamHeader, Data) -> Void)?
    var onEnd: ((End) -> Void)?

    private let connection: NWConnection
    private let trust: Trust
    private var ended = false
    /// Set by TLS when the key that answered is not the one pinned: such a dial is never tried again by itself.
    private var metOtherKey = false
    private(set) var inputsSent = 0
    private var pendingMove: Data?

    init(to endpoint: NWEndpoint, trust: Trust, identity: RemoteIdentity?, alpn: String = RemoteTLS.sessionALPN, queue: DispatchQueue) {
        self.endpoint = endpoint
        self.trust = trust
        self.queue = queue
        final class Box { weak var link: SessionLink? }
        let box = Box()
        if let identity, !trust.isPlain {
            let tls = RemoteTLS.options(identity: identity.tls, role: .client(alpn: alpn), verify: { key in
                guard let key else { return false }
                guard case .pinned(let pin) = trust, pin != key else { return true }
                box.link?.metOtherKey = true
                return false
            }, queue: queue)
            connection = NWConnection(to: endpoint, using: RemoteTLS.parameters(tls: tls, dialing: true))
        } else {
            connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: RemoteTLS.tcpOptions(dialing: true)))
        }
        box.link = self
    }

    /// The key of the Mac that answered, once ready over TLS.
    var peerKey: Data? { RemoteTLS.peerFingerprint(connection) }

    func start(ready: @escaping (SessionLink) -> Void) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.ended else { return }
            switch state {
            case .ready:
                ready(self)
                self.readHeader()
            case .waiting where self.metOtherKey, .failed where self.metOtherKey: self.end(.otherKey)
            case .failed(let error):
                if case .tls = error { self.end(.refused) } else { self.end(.lost) }
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + .seconds(RemoteTLS.dialTimeout)) { [weak self] in
            guard let self, self.connection.state != .ready else { return }
            self.end(.lost)
        }
    }

    func cancel() {
        onEnd = nil
        queue.async { self.ended = true; self.connection.cancel() }
    }

    private func end(_ why: End) {
        guard !ended else { return }
        ended = true
        connection.cancel()
        onEnd?(why)
    }

    // MARK: Sending

    func send(_ kind: StreamMessageKind, _ payload: Data = Data()) {
        let data = StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload).serialized()
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.end(.lost) }
        })
    }

    /// One input event. Moves go at most every 8 ms, the latest alone; any other event first sends a move that waits, so
    /// the pointer is where it should be before a button goes down.
    func send(_ event: InputEvent, window: UInt32? = nil) {
        let payload = window.map { WindowInput(window: $0, event: event).encoded() } ?? Wire.encode(event)
        if case .pointer(.move, _, _) = event {
            let waiting = pendingMove != nil
            pendingMove = payload
            if !waiting { queue.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in self?.flushMove() } }
            return
        }
        flushMove()
        inputsSent += 1
        send(.input, payload)
    }

    func flushMove() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        inputsSent += 1
        send(.input, move)
    }

    // MARK: Reading

    private func readHeader() {
        connection.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self] data, _, _, _ in
            guard let self, !self.ended else { return }
            guard let data, let header = StreamMessage.parseHeader(data),
                  header.payloadLength <= StreamMessage.maxHostPayload(for: header.kind) else { return self.end(.lost) }
            guard header.payloadLength > 0 else { return self.took(header, Data()) }
            self.connection.receive(minimumIncompleteLength: header.payloadLength, maximumLength: header.payloadLength) { [weak self] data, _, _, _ in
                guard let self, !self.ended else { return }
                guard let data, data.count == header.payloadLength else { return self.end(.lost) }
                self.took(header, data)
            }
        }
    }

    private func took(_ header: StreamHeader, _ payload: Data) {
        onMessage?(header, payload)
        if !ended { readHeader() }
    }
}

extension SessionLink.Trust {
    var isPlain: Bool { if case .plain = self { return true } else { return false } }
}
