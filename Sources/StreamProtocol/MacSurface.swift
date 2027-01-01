import Foundation

/// Side slots share a bounded encoder pool with visible background windows.
public struct MacSurface: Codable, Equatable {
    public static let sideLimit = 6
    public static func supportedSlots(_ advertised: Int?) -> Int {
        min(sideLimit, max(1, advertised ?? 2))
    }
    public var window: UInt32?
    public var slot: UInt32?
    public var width: Int
    public var height: Int
    public var motion: Bool
    public var visible: Bool

    public init(window: UInt32? = nil, slot: UInt32? = nil, width: Int, height: Int, motion: Bool = false, visible: Bool = true) {
        self.window = window
        self.slot = slot
        self.width = width
        self.height = height
        self.motion = motion
        self.visible = visible
    }

    public var key: UInt64 { window.map(UInt64.init) ?? (1 << 32 | UInt64(slot ?? 0)) }

    public static func valid(_ requests: [MacSurface]) -> Bool {
        guard requests.count <= sideLimit, requests.filter({ $0.window != nil }).count <= 3,
              Set(requests.map(\.key)).count == requests.count else { return false }
        return requests.allSatisfy { s in
            if let window = s.window { return window != 0 && s.slot == nil && s.width == 0 && s.height == 0 }
            guard let slot = s.slot, (1...UInt32(sideLimit)).contains(slot) else { return false }
            return (1280...5120).contains(s.width) && (720...2880).contains(s.height) &&
                s.width % 4 == 0 && s.height % 4 == 0
        }
    }
}

public struct SurfaceInput: Codable {
    public let slot: UInt32
    public let event: InputEvent
    public init(slot: UInt32, event: InputEvent) { self.slot = slot; self.event = event }
}

public struct SurfacePacket {
    public let key: UInt64
    public let config: Data
    public let frame: Data
    public init(key: UInt64, config: Data, frame: Data) {
        self.key = key
        self.config = config
        self.frame = frame
    }

    public func encode() -> Data {
        var data = Data()
        withUnsafeBytes(of: key.bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(config.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(config)
        data.append(frame)
        return data
    }

    public init?(_ data: Data) {
        guard data.count > 12, data.count <= 32 << 20 else { return nil }
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).bigEndian })
        guard count <= 65536, count < data.count - 12 else { return nil }
        key = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
        config = Data(data.dropFirst(12).prefix(count))
        frame = Data(data.dropFirst(12 + count))
    }
}

/// One instance per encoder. Losing a reference invalidates every following delta.
/// Only the serial send queue owns this state. The retry timer consumes its ticket once.
public struct SurfaceContinuity {
    public enum Action { case send, skip, schedule }
    private var awaitingKey = true
    private var pending = false
    public init() {}

    public mutating func admit(key: Bool, space: Bool) -> Action {
        if space && (key || !awaitingKey) {
            awaitingKey = false
            return .send
        }
        awaitingKey = true
        if pending { return .skip }
        pending = true
        return .schedule
    }

    public mutating func retry() -> Bool {
        guard pending else { return false }
        pending = false
        return awaitingKey
    }
}
