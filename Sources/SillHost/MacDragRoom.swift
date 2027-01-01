import AppKit
import StreamProtocol

/// One owner, one drag, no unauthenticated paths. Cancellation ends the mouse
/// gesture but does not delete a copy already committed by FileStore.
@MainActor
final class MacDragRoom: NSObject {
    private var panel: NSPanel?
    private var pending: [URL] = []
    private var owner: ObjectIdentifier?
    private var start: MacDrag?
    private var cursor: MacDrag?
    private var area = CGRect.null
    private var watchdog: DispatchWorkItem?
    var bounds: CGRect { area }
    private var pressed = false
    private var began = false
    private var following = false
    var inject: ((InputEvent, CGRect, ObjectIdentifier) -> Void)?
    var allowed: ((ObjectIdentifier, StreamSource) -> Bool)?

    func handle(_ event: MacDrag, from id: ObjectIdentifier, rect: CGRect) {
        guard event.isPosition else { return }
        if event.operation == "begin" {
            guard owner == nil, rect.width >= 32, rect.height >= 32, !rect.isNull else { return }
            start = event
            owner = id
            area = rect
        } else {
            guard owner == id, let start, event.follows(start) else { return }
            // The pointer can be released before the file arrives. A failed
            // transfer must still release its reservation after that end.
            if cursor?.operation == "end" && event.operation != "cancel" { return }
            guard rect == area, event.operation != "cancel" else { return stop() }
        }
        cursor = event
        watchdog?.cancel()
        let timeout = DispatchWorkItem { [weak self] in self?.stop() }
        watchdog = timeout
        DispatchQueue.main.asyncAfter(deadline: .now()+30,execute:timeout)
        if following { follow() }
    }
    func received(from id: ObjectIdentifier, transfer: UInt32, files: [URL]) {
        guard owner == id, start?.id == transfer, pending.isEmpty, let cursor, !files.isEmpty else { return }
        guard allowed?(id,cursor.source) == true, files.allSatisfy({ url in
            let m = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
            return m?.isRegularFile == true && m?.isSymbolicLink != true
        }) else { return stop() }
        let at = CGPoint(x: area.minX + cursor.x*area.width, y: area.minY + cursor.y*area.height)
        showPanel(for: files, at: at)
        for n in 1...4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(n)*0.065) { [weak self] in
                guard let self, owner == id, start?.id == transfer else { return }
                guard allowed?(id,cursor.source) == true else { return stop() }
                switch n {
                case 1: inject?(.pointer(.move,x:cursor.x,y:cursor.y),area,id)
                case 2:
                    pressed = true
                    inject?(.pointer(.leftDown,x:cursor.x,y:cursor.y),area,id)
                case 3:
                    guard began else { return stop() }
                    let dx = cursor.x < 0.5 ? 6.0 : -6.0
                    inject?(.pointer(.move,x:cursor.x+dx/area.width,y:cursor.y),area,id)
                default:
                    hidePanel()
                    following = true
                    follow()
                }
            }
        }
    }
    private func follow() {
        guard let id = owner, let cursor, allowed?(id,cursor.source) == true else { return stop() }
        inject?(.pointer(.move,x:cursor.x,y:cursor.y),area,id)
        if cursor.operation == "end" { stop(drop:true) }
    }
    func stop(from id: ObjectIdentifier? = nil, drop: Bool = false) {
        guard let device = owner, id == nil || device == id else { return }
        owner = nil
        watchdog?.cancel()
        watchdog = nil
        hidePanel()
        if pressed, let cursor {
            if !drop, began, allowed?(device,cursor.source) == true {
                for down in [true,false] { inject?(.key(hidUsage:0x29,down:down,modifiers:0),area,device) }
            }
            inject?(.pointer(.leftUp,x:cursor.x,y:cursor.y),area,device)
        }
        pending = []
        pressed = false
        began = false
        following = false
        cursor = nil
        start = nil
    }
    /// A nonactivating source for the host-side copy gesture.
    func showPanel(for urls: [URL], at point: CGPoint) {
        hidePanel()
        pending = urls
        let screenH = NSScreen.screens.first?.frame.height ?? 0
        let p = NSPanel(contentRect: NSRect(x: point.x - 4, y: screenH - point.y - 4, width: 8, height: 8),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = NSColor.black.withAlphaComponent(0.01)
        p.hidesOnDeactivate = false
        let view = MacDragStart(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
        view.onPress = { [weak self] event in self?.begin(from: view, event: event) }
        p.contentView = view
        p.orderFrontRegardless()
        panel = p
    }

    /// The panel out of the way: once the drag is under way, the app under it is the drag's target.
    func hidePanel() {
        panel?.close()
        panel = nil
    }

    private func begin(from view: NSView, event: NSEvent) {
        let items = pending.map { url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: 0, y: 0, width: 8, height: 8), contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        guard !items.isEmpty else { return }
        began = true
        view.beginDraggingSession(with: items, event: event, source: self)
    }
}
extension MacDragRoom: NSDraggingSource {
    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
private final class MacDragStart: NSView {
    var onPress: ((NSEvent) -> Void)?
    override func mouseDown(with event: NSEvent) { onPress?(event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
