import AppKit
import StreamProtocol

/// AppKit reports incremental values. Anchor each gesture once in picture coordinates.
struct NativePinch {
    enum Kind { case magnify, rotate }
    let kind: Kind
    private var anchor: CGPoint?

    init(_ kind: Kind) { self.kind = kind }

    private func event(_ phase: PinchPhase, at p: CGPoint, delta: Double) -> InputEvent {
        switch kind {
        case .magnify: return .magnify(phase, x: p.x, y: p.y, amount: delta)
        case .rotate: return .rotate(phase, x: p.x, y: p.y, degrees: delta)
        }
    }

    mutating func finish() -> InputEvent? {
        guard let anchor else { return nil }
        self.anchor = nil
        return event(.ended, at: anchor, delta: 0)
    }

    mutating func take(_ phase: NSEvent.Phase, at point: CGPoint?, delta: Double) -> [InputEvent] {
        if phase.contains(.cancelled) || !delta.isFinite {
            return [finish()].compactMap { $0 }
        }
        var result: [InputEvent] = []
        if phase.contains(.began) || phase.isEmpty {
            if let end = finish() { result.append(end) }
            guard let point else { return result }
            anchor = point
            result.append(event(.began, at: point, delta: 0))
        }
        guard let anchor else { return result }
        if delta != 0 { result.append(event(.changed, at: anchor, delta: delta)) }
        if phase.contains(.ended) || phase.isEmpty, let end = finish() { result.append(end) }
        return result
    }
}
