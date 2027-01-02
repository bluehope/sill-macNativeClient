import AppKit
import Combine
import StreamProtocol

/// The clipboard's text and images between this Mac and the controlled one (kind 32), for a host that
/// shares it and while Share Clipboard is on (the status item; on by default): a copy made on either
/// Mac becomes the other's clipboard as it is made (each side looks four times a second). Connecting
/// overwrites neither. Main thread.
final class ClipboardSync {
    static let defaultsKey = "SillClient.shareClipboard"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) == nil || UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    /// What is shared while it is on, each on by default: copies made here, copies made there, and images either way. From the
    /// viewer of 7547.
    enum Part: String, CaseIterable {
        case sends = "SillClient.clipboardSends", receives = "SillClient.clipboardReceives", images = "SillClient.clipboardImages"

        var on: Bool {
            get { UserDefaults.standard.object(forKey: rawValue) as? Bool ?? true }
            nonmutating set { UserDefaults.standard.set(newValue, forKey: rawValue) }
        }
    }

    /// macOS does not let this app read the clipboard by itself, so copies here go nowhere (copies from there still come).
    static var blocked: Bool { ClipboardPolicy.viewerNeedsAccessHelp(access: ClipboardPasteboard.access, switchOn: enabled && Part.sends.on) }

    private let client: StreamClient
    /// The local clipboard's changeCount when it last went across or was set from the other Mac.
    private var synced: Int?
    private var subscriptions = Set<AnyCancellable>()
    private var timer: Timer?
    private var subscribed = false
    private var accepting: Clipboard?

    init(client: StreamClient) {
        self.client = client
        client.onClipboard = { [weak self] clip in self?.received(clip) }
        client.$hostClipboard.removeDuplicates().sink { [weak self] capability in
            // A reset and the next list can arrive before the queued update: forget the old
            // connection now so even a reconnect with the same generation subscribes again.
            if !ClipboardPolicy.hostTakes(capability) {
                self?.subscribed = false
                self?.accepting = nil
            }
            DispatchQueue.main.async { self?.updateSubscription() }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateSubscription() }
        }.store(in: &subscriptions)
        client.onMoved = { [weak self] in
            self?.subscribed = false
            self?.updateSubscription()
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.sendIfChanged() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func updateSubscription() {
        guard client.connected, var request = ClipboardPolicy.viewerSubscription(hostClipboard: client.hostClipboard) else {
            subscribed = false
            accepting = nil
            return
        }
        if Self.enabled {
            if !Part.images.on { request.accepts = nil }                    // text alone
            if !Part.receives.on { request = Clipboard(stop: true) }
            guard !subscribed || accepting != request else { return }
            synced = nil
            client.sendClipboard(request)
            subscribed = true
            accepting = request
        } else if subscribed {
            client.sendClipboard(Clipboard(stop: true))
            subscribed = false
            accepting = nil
        }
    }

    private func received(_ clip: Clipboard) {
        guard Self.enabled, Part.receives.on, subscribed, ClipboardPolicy.hostTakes(client.hostClipboard) else { return }
        let images = Part.images.on && (client.hostClipboard ?? 0) >= ClipboardPolicy.imageGeneration
        let clip = Clipboard(text: clip.text, image: images ? clip.image : nil)
        guard clip.text != nil || clip.image != nil, let payload = clip.payload(within: ClipboardPolicy.maxPayload),
              let clip = Wire.decode(Clipboard.self, from: payload) else { return }
        ClipboardPasteboard.write(clip)
        synced = ClipboardPasteboard.canRead ? NSPasteboard.general.changeCount : nil
    }

    private func sendIfChanged() {
        let board = NSPasteboard.general
        updateSubscription()
        guard Self.enabled, Part.sends.on, client.connected, subscribed, ClipboardPolicy.hostTakes(client.hostClipboard),
              ClipboardPolicy.viewerMayRead(access: ClipboardPasteboard.access) else { synced = nil; return }
        guard let synced else { self.synced = board.changeCount; return }
        guard board.changeCount != synced else { return }
        self.synced = board.changeCount
        guard !ClipboardPasteboard.fromOtherMac else { return }   // the other Mac's copy, or one Sill here wrote
        send(ClipboardPasteboard.read(imageLimit: Part.images.on && (client.hostClipboard ?? 0) >= ClipboardPolicy.imageGeneration
                                      ? Clipboard.maxImageFromDevice : 0))
    }

    private func send(_ clip: Clipboard) {
        guard clip.text != nil || clip.image != nil else { return }
        client.sendClipboard(clip)
        if !Self.enabled || !Part.receives.on { client.sendClipboard(Clipboard(stop: true)) }   // a copy sent asks for theirs too
    }

    /// The clipboard's text now, whatever is shared by itself.
    func sendNow() {
        guard client.connected, ClipboardPolicy.hostTakes(client.hostClipboard) else { return }
        send(ClipboardPasteboard.read(imageLimit: 0))
    }
}
