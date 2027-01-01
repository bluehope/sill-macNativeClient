import AppKit
import AVFoundation
import MacViewerKit
import StreamProtocol

final class PictureView: NSView {
    var beginLiveCopy: (([URL], CGPoint) -> ((String,CGPoint) -> Void)?)?
    private var copyGesture: ((String,CGPoint) -> Void)?
    private func dropPoint(_ sender: NSDraggingInfo) -> CGPoint? {
        Picture.position(convert(sender.draggingLocation, from:nil),in:content,dragging:false)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let at = dropPoint(sender) else { return [] }
        copyGesture?("move",at)
        return dropFiles != nil && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        copyGesture?("cancel",.zero)
        copyGesture = nil
    }
    override func draggingEnded(_ sender: NSDraggingInfo) { draggingExited(sender) }
    var dropFiles: (([URL], CGPoint) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard dropFiles != nil, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return [] }
        if NSEvent.modifierFlags.contains(.option), let beginLiveCopy, let at = dropPoint(sender),
           let urls = sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] {
            copyGesture = beginLiveCopy(urls,at)
        }
        return .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let dropFiles, let point = Picture.position(convert(sender.draggingLocation, from: nil), in: content, dragging: false),
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                 options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        if let copyGesture {
            self.copyGesture = nil
            copyGesture("end",point)
        } else { dropFiles(urls, point) }
        return true
    }
    var remoteSwipe: ((String) -> Bool)?
    // The focused view may still hold an old picture during a source change.
    // The owner validates the current session and the particular stream.
    var shortcutTarget: (() -> Bool)?
    var acceptsShortcuts: Bool {
        NSApp.isActive && window?.isKeyWindow == true && window?.firstResponder === self &&
            !isHiddenOrHasHiddenAncestor && !awaitingDisplay && frameSize != .zero &&
            send != nil && shortcutTarget?() == true
    }

    static func swipeName(x: CGFloat, y: CGFloat) -> String? {
        guard x.isFinite, y.isFinite, x != 0 || y != 0 else { return nil }
        if abs(x) > abs(y) { return x > 0 ? TrackpadGesture.swipeRight : TrackpadGesture.swipeLeft }
        return y > 0 ? TrackpadGesture.swipeDown : TrackpadGesture.swipeUp
    }

    func forwardSwipe(x: CGFloat, y: CGFloat) -> Bool {
        guard acceptsShortcuts, let name = Self.swipeName(x: x, y: y) else { return false }
        return remoteSwipe?(name) == true
    }

    override func swipe(with event: NSEvent) {
        guard !LocalHostInput.posted(event) else { return }
        if !forwardSwipe(x: event.deltaX, y: event.deltaY) { super.swipe(with: event) }
    }

    private(set) var video = AVSampleBufferDisplayLayer()
    private var presentation = UUID()

    func desktopSink() -> VideoSink {
        let token = UUID()
        presentation = token
        replaceVideo(AVSampleBufferDisplayLayer())
        return VideoSink(renderer: video.sampleBufferRenderer) { [weak self] in
            // Create the detached layer on the transport queue. Its attachment
            // precedes the corresponding ready/retry event on the main queue.
            let next = AVSampleBufferDisplayLayer()
            DispatchQueue.main.async {
                guard let self, self.presentation == token else { return }
                self.replaceVideo(next)
            }
            return next.sampleBufferRenderer
        }
    }

    private func replaceVideo(_ next: AVSampleBufferDisplayLayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        showDetail(nil)
        next.videoGravity = .resizeAspect
        next.frame = bounds
        next.contentsScale = window?.backingScaleFactor ?? 1
        layer?.replaceSublayer(video, with: next)
        video = next
        CATransaction.commit()
    }
    private let textLayer = CALayer()
    private var detailRegion: Focus?
    private(set) var detailsShown = 0
    var frameSize = CGSize.zero { didSet { if oldValue != frameSize { showDetail(nil) } } }

    private var reconnecting: NSTextField?

    var awaitingDisplay: Bool { reconnecting != nil }

    func awaitDisplay(newConnection: Bool = false) {
        if newConnection { replaceVideo(AVSampleBufferDisplayLayer()) }
        canSwitchInput = false
        frameSize = .zero
        releaseInput()
        guard reconnecting == nil else { return }
        let label = NSTextField(labelWithString: "Studio 화면 재연결 중…")
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        reconnecting = label
    }

    func displayReady(_ size: CGSize, inputSource: Bool) {
        // Forget keys pressed during a disconnect before allowing new events.
        if frameSize == .zero { releaseInput() }
        reconnecting?.removeFromSuperview()
        reconnecting = nil
        frameSize = size
        canSwitchInput = inputSource
    }

    func showDetail(_ patch: TextPatch?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        detailRegion = nil
        textLayer.contents = nil
        guard let patch, patch.region.valid, patch.bgra.count == Detail.byteCount,
              frameSize == CGSize(width: patch.region.width, height: patch.region.height),
              let provider = CGDataProvider(data: patch.bgra as CFData),
              let image = CGImage(width: Detail.w, height: Detail.h, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: Detail.w * 4, space: Detail.rgb,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                                      .union(.byteOrder32Little), provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else { return }
        detailRegion = patch.region
        textLayer.contents = image
        positionDetail()
        detailsShown += 1
    }

    private func positionDetail() {
        guard let region = detailRegion else { return }
        let rect = content
        let sx = rect.width / CGFloat(region.width), sy = rect.height / CGFloat(region.height)
        textLayer.frame = CGRect(x: rect.minX + CGFloat(region.x) * sx, y: rect.minY + CGFloat(region.y) * sy,
                                 width: CGFloat(Detail.w) * sx, height: CGFloat(Detail.h) * sy)
    }
    var send: ((InputEvent) -> Void)?
    var changed: (() -> Void)?
    var canSwitchInput = false { didSet { refreshShortcut() } }
    private lazy var shortcut = LanguageShortcut { [weak self] in self?.switchInput() }
    private var binding: InputBinding?
    private var swallowed: UInt16?
    private var held = Set<UInt16>()
    private var left = false, right = false
    private var auxiliary = Set<AuxiliaryMouseButton>()
    private var last = CGPoint(x: 0.5, y: 0.5)
    private var tracked: NSTrackingArea?
    private var lastPixels = CGSize.zero
    private var scrollInProgress = false
    private var momentum = false
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    private var content: CGRect { Picture.rect(video: frameSize, in: bounds) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        video.videoGravity = .resizeAspect
        layer?.addSublayer(video)
        layer?.addSublayer(textLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.contentsScale = window?.backingScaleFactor ?? 1
        video.frame = bounds
        positionDetail()
        CATransaction.commit()
        let pixels = convertToBacking(bounds).size
        if pixels != lastPixels {
            lastPixels = pixels
            changed?()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        video.contentsScale = window?.backingScaleFactor ?? 1
        changed?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracked { removeTrackingArea(tracked) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracked = area
        addTrackingArea(area)
    }

    private func position(_ event: NSEvent) -> CGPoint? {
        Picture.position(convert(event.locationInWindow, from: nil), in: content, dragging: left || right || !auxiliary.isEmpty)
    }

    private func pointer(_ action: PointerAction, _ event: NSEvent) {
        guard !LocalHostInput.posted(event) else { return }
        guard let p = position(event) else { return }
        last = p
        switch action {
        case .leftDown: dragOffer = nil; left = true
        case .rightDown: right = true
        case .leftUp: dragOffer = nil; guard left else { return }; left = false
        case .rightUp: guard right else { return }; right = false
        case .move: break
        default:
            guard let button = action.auxiliary else { return }
            if action.isPress {
                guard auxiliary.insert(button).inserted else { return }
            } else {
                guard auxiliary.remove(button) != nil else { return }
            }
        }
        send?(.pointer(action, x: p.x, y: p.y))
    }

    override func mouseMoved(with event: NSEvent) {
        if let surface = superview as? ViewerSurface {
            let point = surface.convert(event.locationInWindow, from: nil)
            surface.track(point)
            if !surface.panel.isHidden && surface.panel.frame.contains(point) { return }
        }
        pointer(.move, event)
    }
    private var dragOffer: (MacDrag,ViewerSession)?
    func receivedOffer(_ offer: MacDrag, from client: ViewerSession?) {
        guard left, let client else { return }
        dragOffer = (offer,client)
    }
    override func mouseDragged(with event: NSEvent) {
        if left, let (offer,client) = dragOffer, let name = offer.name,
           !bounds.contains(convert(event.locationInWindow,from:nil)) {
            dragOffer = nil
            left = false
            for down in [true,false] { send?(.key(hidUsage:0x29,down:down,modifiers:0)) }
            send?(.pointer(.leftUp,x:last.x,y:last.y))
            MacDragPromise(offer,name,client).begin(self,event:event)
            return
        }
        pointer(.move,event)
    }
    override func rightMouseDragged(with event: NSEvent) { pointer(.move, event) }
    override func mouseDown(with event: NSEvent) {
        // Drag the compact local window from the top center. The remote
        // controls and the rest of its title bar remain interactive.
        let point = convert(event.locationInWindow, from: nil)
        if let window, window.styleMask.contains(.fullSizeContentView),
           point.y < 8, abs(point.x - bounds.midX) < min(120, bounds.width * 0.25) {
            window.performDrag(with: event)
            return
        }
        window?.makeFirstResponder(self)
        pointer(.leftDown, event)
    }
    override func mouseUp(with event: NSEvent) { pointer(.leftUp, event) }
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointer(.rightDown, event)
    }
    override func rightMouseUp(with event: NSEvent) { pointer(.rightUp, event) }

    override func otherMouseDown(with event: NSEvent) {
        guard let button = AuxiliaryMouseButton(rawValue: event.buttonNumber) else {
            super.otherMouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        pointer(button.down, event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard let button = AuxiliaryMouseButton(rawValue: event.buttonNumber), auxiliary.contains(button) else {
            super.otherMouseDragged(with: event)
            return
        }
        pointer(.move, event)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let button = AuxiliaryMouseButton(rawValue: event.buttonNumber) else {
            super.otherMouseUp(with: event)
            return
        }
        pointer(button.up, event)
    }

    private var zoom = NativePinch(.magnify)
    private var turn = NativePinch(.rotate)

    override func magnify(with event: NSEvent) {
        guard !LocalHostInput.posted(event) else { return }
        let point = position(event)
        for input in zoom.take(event.phase, at: point, delta: Double(event.magnification)) { send?(input) }
    }

    override func rotate(with event: NSEvent) {
        guard !LocalHostInput.posted(event) else { return }
        let point = position(event)
        for input in turn.take(event.phase, at: point, delta: Double(event.rotation)) { send?(input) }
    }

    private func finishScroll() {
        if scrollInProgress { send?(.scrollGesture(.ended, x: last.x, y: last.y)) }
        if momentum { send?(.scrollGesture(.momentumEnded, x: last.x, y: last.y)) }
        scrollInProgress = false
        momentum = false
    }

    override func scrollWheel(with event: NSEvent) {
        guard !LocalHostInput.posted(event) else { return }
        guard let p = position(event) else { return finishScroll() }
        last = p
        if event.phase.contains(.began) || event.momentumPhase.contains(.began) {
            finishScroll()
            momentum = event.momentumPhase.contains(.began)
            scrollInProgress = !momentum
            send?(.scrollGesture(momentum ? .momentumBegan : .began, x: p.x, y: p.y))
        }
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            send?(.scroll(x: p.x, y: p.y, dx: unit * event.scrollingDeltaX / content.width,
                          dy: unit * event.scrollingDeltaY / content.height))
        }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty ||
            !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty { finishScroll() }
    }

    static func systemChord(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        switch event.keyCode {
        case 48, 49, 50: return flags.contains(.command)
        case 20, 21, 23: return flags.contains([.command, .shift])
        case 123...126: return flags.contains(.control)
        default: return false
        }
    }

    private var systemKeys = Set<UInt16>()
    func takeSystemChord(_ event: NSEvent) -> Bool {
        guard send != nil, frameSize != .zero else { return false }
        if event.type == .keyUp, systemKeys.remove(event.keyCode) != nil {
            key(event, down: false)
            return true
        }
        guard event.type == .keyDown, Self.systemChord(event) else { return false }
        systemKeys.insert(event.keyCode)
        key(event, down: true)
        return true
    }

    func refreshShortcut() {
        if window?.isKeyWindow == true && window?.firstResponder === self {
            SystemKeyTap.shared.attach(self)
        } else { SystemKeyTap.shared.detach(self) }
        let focused = canSwitchInput && window?.isKeyWindow == true && window?.firstResponder === self
        binding = focused ? InputBinding.current() : nil
        if let binding { shortcut.start(binding) } else { shortcut.stop() }
    }

    func switchInput() {
        guard canSwitchInput, window?.isKeyWindow == true else { return }
        releaseInput()
        send?(.inputSource(language: nil))
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        DispatchQueue.main.async { [weak self] in self?.refreshShortcut() }
        return true
    }

    private func key(_ event: NSEvent, down: Bool) {
        guard !LocalHostInput.posted(event) else { return }
        // Only key events have a repeat bit. Modifier changes are flagsChanged.
        if event.type == .keyDown && event.isARepeat { return }
        if down, binding?.matches(event.keyCode, event.modifierFlags) == true {
            switchInput()
            swallowed = event.keyCode
            return
        }
        if !down, event.keyCode == swallowed { swallowed = nil; return }
        guard let usage = KeyTable.usage[event.keyCode] else { return }
        if down {
            guard held.insert(usage).inserted else { return }
        } else if held.remove(usage) == nil { return }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control, .capsLock])
        send?(.key(hidUsage: usage, down: down, modifiers: UInt64(flags.rawValue)))
    }

    override func keyDown(with event: NSEvent) { key(event, down: true) }
    override func keyUp(with event: NSEvent) { key(event, down: false) }

    private static let modifierFlags: [UInt16: NSEvent.ModifierFlags] = [
        0xe0: .control, 0xe4: .control, 0xe1: .shift, 0xe5: .shift,
        0xe2: .option, 0xe6: .option, 0xe3: .command, 0xe7: .command, 0x39: .capsLock
    ]

    override func flagsChanged(with event: NSEvent) {
        guard !LocalHostInput.posted(event) else { return }
        guard let usage = KeyTable.usage[event.keyCode] else { return }
        guard let flag = Self.modifierFlags[usage] else { return }
        key(event, down: event.modifierFlags.contains(flag) && !held.contains(usage))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard acceptsShortcuts, event.type == .keyDown, !LocalHostInput.posted(event),
              !Self.systemChord(event),
              event.modifierFlags.contains(.command), KeyTable.usage[event.keyCode] != nil,
              ![12, 13, 4, 46].contains(event.keyCode),
              !([3, 17].contains(event.keyCode) && event.modifierFlags.contains(.control)) else { return false }
        // AppKit can consume keyUp for a menu equivalent. Finish the chord here.
        key(event, down: true)
        key(event, down: false)
        return true
    }

    func releaseInput() {
        dragOffer = nil
        draggingExited(nil)
        systemKeys.removeAll()
        swallowed = nil
        if let end = zoom.finish() { send?(end) }
        if let end = turn.finish() { send?(end) }
        finishScroll()
        if left { send?(.pointer(.leftUp, x: last.x, y: last.y)) }
        if right { send?(.pointer(.rightUp, x: last.x, y: last.y)) }
        for button in auxiliary { send?(.pointer(button.up, x: last.x, y: last.y)) }
        auxiliary.removeAll()
        left = false
        right = false
        // The Host releases any modifier missing from a key's flags. Keep
        // the remaining modifiers until their own up, even on focus loss.
        for usage in held.sorted() {
            held.remove(usage)
            let flags = held.reduce(into: NSEvent.ModifierFlags()) { result, key in
                if let flag = Self.modifierFlags[key] { result.insert(flag) }
            }
            send?(.key(hidUsage: usage, down: false, modifiers: UInt64(flags.rawValue)))
        }
    }

    override func resignFirstResponder() -> Bool {
        SystemKeyTap.shared.detach(self)
        binding = nil
        shortcut.stop()
        releaseInput()
        return super.resignFirstResponder()
    }
}
