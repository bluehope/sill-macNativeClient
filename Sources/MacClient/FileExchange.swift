import Foundation
import CryptoKit
import StreamProtocol

/// Files between the two Macs over main's own transfers (kinds 34 and 49), one each way at a time. This Mac sends only what is
/// dropped on the picture, and receives only after Get Files in the menu, whose files the person at the other Mac picks. Each
/// file's checksum is compared, and a part of a file that did not come whole is removed. Everything runs on the session's queue.
final class FileExchange {
    typealias Emit = (StreamMessageKind, Data) -> Void
    let emit: Emit
    let feedback: (String) -> Void
    private var sender: FileSender?
    private var sources = [UInt32: (URL, UInt64)]()
    private var reader: FileHandle?
    private var hash = SHA256()
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(emit: @escaping Emit, feedback: @escaping (String) -> Void) {
        self.emit = emit
        self.feedback = feedback
    }

    private func control(_ t: FileTransfer) {
        if let payload = t.payload { emit(.fileTransfer, payload) }
    }
    private func resetSender() {
        try? reader?.close()
        reader = nil
        sender = nil
        sources.removeAll()
        hash = SHA256()
    }
    func reset() {
        resetSender()
        resetReceiver()
    }
    func offer(_ urls: [URL], at point: CGPoint?) {
        guard sender == nil, (1...FilePolicy.maxFiles).contains(urls.count) else {
            feedback("Files are being sent already, or there are too many.")
            return
        }
        var files = [FileTransfer.File]()
        var total = UInt64(0)
        for url in urls {
            guard url.isFileURL, let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  meta.isRegularFile == true, meta.isSymbolicLink != true, let n = meta.fileSize,
                  n >= 0, UInt64(n) <= FilePolicy.maxBytes - total else {
                resetSender()
                feedback("Only files can be sent, not folders. Check their size and permissions.")
                return
            }
            total += UInt64(n)
            var id = UInt32.random(in: 1...UInt32.max)
            while sources[id] != nil { id = .random(in: 1...UInt32.max) }
            files.append(.init(id: id, name: FileNames.clean(url.lastPathComponent), size: UInt64(n)))
            sources[id] = (url, UInt64(n))
        }
        let transfer = UInt32.random(in: 1...UInt32.max)
        guard transfer != pick?.0 else { resetSender(); return }
        let request = FileTransfer.offer(transfer: transfer, files: files,
                                         drop: point.map { .init(x: $0.x, y: $0.y) })
        guard let bytes = request.payload else { resetSender(); feedback("Too many files."); return }
        sender = FileSender(transfer: transfer, files: files.map { .init(id: $0.id, size: $0.size) }, now: now)
        emit(.fileTransfer, bytes)
        feedback("Sending files…")
    }
    func handle(_ t: FileTransfer) {
        guard let transfer = t.transfer else { return }
        if sender?.transfer != transfer { receiveControl(t); return }
        let actions: [FileSender.Action]
        switch FileOp(rawValue: t.op) {
        case .answer: actions = sender?.answered(t, now: now) ?? []
        case .ack: actions = sender?.acked(file: t.file, offset: t.offset, now: now) ?? []
        case .done: actions = sender?.done(t) ?? []
        case .cancel: actions = sender?.peerCancelled(t.reason) ?? []
        default: return
        }
        dispatch(actions)
        pump()
    }
    private func dispatch(_ actions: [FileSender.Action]) {
        for action in actions {
            switch action {
            case .send(let t): control(t)
            case .stopped(let reason, _):
                resetSender()
                feedback(stopped(reason, fallback: "The files were not sent."))
            case .completed(let result):
                resetSender()
                feedback(result.dropRefused == nil ? "Files sent." : "Files saved on the other Mac. The app did not take the drop.")
            default: break
            }
        }
    }
    private func pump() {
        // Bounded, ACK-paced reads. Do not queue the complete file on the video connection.
        do {
            while let work = sender?.next(window: FileFlow.shared) {
                switch work {
                case .sendPart(let id, let offset, let count):
                    guard let (url, size) = sources[id] else { throw CocoaError(.fileReadUnknown) }
                    if reader == nil {
                        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
                        reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                        var info = stat()
                        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                              info.st_size == Int64(size) else { throw CocoaError(.fileReadUnknown) }
                    }
                    guard let bytes = try reader?.read(upToCount: count), bytes.count == count else { throw CocoaError(.fileReadUnknown) }
                    hash.update(data: bytes)
                    emit(.fileChunk, FileChunk.pack(id: id, name: "", total: size, offset: offset, bytes: bytes))
                case .sendEnd(let id):
                    guard let sender else { return }
                    try reader?.close()
                    reader = nil
                    control(.end(transfer: sender.transfer, file: id, sha256: Base64URL.encode(Data(hash.finalize()))))
                    hash = SHA256()
                default: return
                }
            }
        } catch {
            let stop = sender?.stop(.cantRead, tellPeer: true) ?? []
            dispatch(stop)
        }
    }
    func tick() {
        let actions = sender?.tick(now: now) ?? []
        dispatch(actions)
        receiverTick()
    }

    // Inbound transfers are limited to a pick initiated by this Viewer.
    private var pick: (UInt32, Double, URL)?
    private var receiver: FileReceiver?
    private var partial: URL?
    private var writer: FileHandle?
    private var receivedHash = SHA256()

    func request(into folder: URL) {
        guard folder.isFileURL, pick == nil else { feedback("Files are being received already."); return }
        var id = UInt32.random(in: 1...UInt32.max)
        while id == sender?.transfer { id = .random(in: 1...UInt32.max) }
        pick = (id, now, folder)
        control(.pick(transfer: id))
        feedback("Choose the files on the other Mac.")
    }
    private func stopped(_ reason: String?, fallback: String) -> String {
        switch reason.flatMap(FileReason.init(rawValue:)) {
        case .rate: return "That was too soon after the last time. Try again in a moment."
        case .busy: return "The other Mac is busy with other files. Try again after them."
        default: return fallback
        }
    }

    private func receiveControl(_ t: FileTransfer) {
        guard let id = t.transfer else { return }
        switch FileOp(rawValue: t.op) {
        case .offer:
            guard receiver == nil, let pick, t.sync != true, let offer = FilePolicy.offer(t),
                  FilePolicy.askedFor(offer, pick: pick.0, pickedAt: pick.1, now: now) else {
                control(.refused(transfer: id, reason: .declined))
                return
            }
            let reason = FilePolicy.answer(offer, shareFiles: true, paired: true, locked: false, rateAdmits: true,
                                           runningFromDevice: 0, runningOnMac: 0) {
                let values = try? pick.2.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                return values?.volumeAvailableCapacity.map { UInt64(max(0, $0)) }
            }
            if let reason {
                control(.refused(transfer: id, reason: reason))
                feedback("Not received: check the size of the files and the free space here.")
                return resetReceiver()
            }
            receiver = FileReceiver(offer: offer, place: "this Mac", now: now)
            let actions = receiver?.accept(now: now) ?? []
            receive(actions)
        case .end where receiver?.transfer == id:
            let actions = receiver?.end(file: t.file, sha256: t.sha256, now: now) ?? []
            receive(actions)
        case .cancel where pick?.0 == id:
            resetReceiver()
            feedback(stopped(t.reason, fallback: "The other Mac cancelled it."))
        default: break
        }
    }
    func chunk(_ data: Data) {
        guard receiver?.takesParts == true else { return }
        guard let part = FileChunk.unpack(data) else { return fail(.damaged) }
        let actions = receiver?.part(id: part.id, total: part.total, offset: part.offset, count: part.bytes.count, now: now) ?? []
        receive(actions, bytes: part.bytes)
    }
    private func fail(_ reason: FileReason) {
        if let pick { control(.cancel(transfer: pick.0, reason: reason)) }
        resetReceiver()
        feedback("Receiving stopped. The unfinished file was removed.")
    }
    private func receive(_ actions: [FileReceiver.Action], bytes: Data = Data()) {
        guard let folder = pick?.2 else { return }
        do {
            for action in actions {
                switch action {
                case .send(let t): control(t)
                case .open:
                    let url = folder.appendingPathComponent(".sill-" + UUID().uuidString + ".part")
                    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                    guard fd >= 0 else { return fail(.cantSave) }
                    partial = url
                    writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    receivedHash = SHA256()
                case .write(_, _, let count):
                    guard let writer, count == bytes.count else { return fail(.damaged) }
                    try writer.write(contentsOf: bytes)
                    receivedHash.update(data: bytes)
                case .finish(let id, let expected):
                    guard let partial, let writer,
                          let entry = receiver?.files.first(where: { $0.id == id }),
                          Base64URL.encode(Data(receivedHash.finalize())) == expected else { return fail(.damaged) }
                    try writer.close()
                    self.writer = nil
                    let fm = FileManager.default
                    guard let name = FileNames.unique(entry.name, taken: { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }),
                          !name.contains("/"), name != ".", name != ".." else { return fail(.cantSave) }
                    let destination = folder.appendingPathComponent(name)
                    try fm.moveItem(at: partial, to: destination)
                    self.partial = nil
                    let next = receiver?.finished(id, .kept(name), now: now) ?? []
                    receive(next)
                case .completed(let names):
                    feedback("Received \(names.count) file\(names.count == 1 ? "" : "s").")
                    resetReceiver()
                case .deletePartials: removePartial()
                case .stopped: resetReceiver(); feedback("Receiving stopped.")
                }
            }
        } catch { fail(.cantSave) }
    }
    private func receiverTick() {
        if let pick, receiver == nil, now - pick.1 > FilePolicy.panelLimit + FilePolicy.pickSlack {
            return fail(.noAnswer)
        }
        let actions = receiver?.tick(now: now) ?? []
        receive(actions)
    }
    private func removePartial() {
        try? writer?.close()
        writer = nil
        if let partial { try? FileManager.default.removeItem(at: partial) }
        partial = nil
    }
    private func resetReceiver() {
        removePartial()
        pick = nil
        receiver = nil
    }
    deinit { resetReceiver() }
}
