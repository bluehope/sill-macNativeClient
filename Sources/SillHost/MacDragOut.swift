import AppKit
import StreamProtocol

/// A one-use offer for the regular file dragged by this connection. The Viewer
/// only sees a display name. An unrelated drop, a lock or a new press revokes it.
@MainActor
final class MacDragOut {
    private var timer: Timer?
    private var owner: ObjectIdentifier?
    private var pressed = false
    private var baseline = 0
    private var deadline = 0.0
    private var file: (MacDrag, URL, AnyHashable)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    func clear(_ id: ObjectIdentifier? = nil) {
        guard id == nil || id == owner else { return }
        timer?.invalidate()
        timer = nil
        owner = nil
        pressed = false
        file = nil
    }
    private func identity(_ url: URL) -> AnyHashable? {
        guard url.isFileURL, let meta = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey,.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey,.isHiddenKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, meta.isHidden != true,
              let size = meta.fileSize, size >= 0, UInt64(size) <= FilePolicy.maxBytes else { return nil }
        return meta.fileResourceIdentifier as? AnyHashable
    }
    func track(_ action: PointerAction, from id: ObjectIdentifier, source: StreamSource,
               publish: @escaping (MacDrag) -> Void) {
        if action == .leftDown {
            clear()
            owner = id
            pressed = true
            deadline = now + 15
            baseline = NSPasteboard(name:.drag).changeCount
        } else if action == .leftUp, owner == id {
            pressed = false
            timer?.invalidate()
            timer = nil
            if file == nil { clear() }
        } else if action == .move, pressed, owner == id, timer == nil, file == nil {
            let t = Timer(timeInterval:0.075,repeats:true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.owner == id, self.pressed, self.file == nil else { return }
                    guard self.now < self.deadline else { return self.clear() }
                    let board = NSPasteboard(name:.drag)
                    guard self.baseline != board.changeCount else { return }
                    guard let files = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],
                          files.count == 1, let url = files.first, let identity = self.identity(url) else { return }
                    let event = MacDrag("offer",id:UInt32.random(in:1...UInt32.max),source:source,
                                        name:FileNames.clean(url.lastPathComponent))
                    self.file = (event,url,identity)
                    self.deadline = self.now + 60
                    self.timer?.invalidate()
                    self.timer = nil
                    publish(event)
                }
            }
            timer = t
            RunLoop.main.add(t,forMode:.common)
        }
    }
    func claim(_ request: MacDrag, from id: ObjectIdentifier) -> URL? {
        guard owner == id, !pressed, request.operation == "fetch", let transfer = request.request, transfer != 0,
              let (event,url,proof) = file, request.id == event.id, request.source == event.source else { return nil }
        defer { clear() }
        let fresh = URL(fileURLWithPath:url.path)
        guard now < deadline, identity(fresh) == proof else { return nil }
        return fresh
    }
}
