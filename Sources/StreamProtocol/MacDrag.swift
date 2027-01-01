import Foundation

/// Negotiated on the native Mac client only. File bytes and receipts still use
/// the standard transfer. Never accept a path or a pasteboard as a request.
public struct MacDrag: Codable, Sendable {
    public let operation: String
    public let id: UInt32
    public let source: StreamSource
    public let x: Double
    public let y: Double
    public let name: String?
    public let request: UInt32?
    public init(_ operation: String, id: UInt32, source: StreamSource, point: CGPoint? = nil,
                name: String? = nil, request: UInt32? = nil) {
        self.operation = operation
        self.id = id
        self.source = source
        self.x = Double(point?.x ?? 0)
        self.y = Double(point?.y ?? 0)
        self.name = name
        self.request = request
    }
    public var isPosition: Bool {
        id > 0 && ["begin","move","end","cancel"].contains(operation) && source != .none &&
            (0...1).contains(x) && (0...1).contains(y) && name == nil && request == nil
    }
    public func follows(_ start: MacDrag) -> Bool {
        isPosition && start.operation == "begin" && start.isPosition && operation != "begin" &&
            source == start.source && id == start.id
    }
}
