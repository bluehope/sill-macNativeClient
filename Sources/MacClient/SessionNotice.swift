import AppKit

/// The other Mac's lock, said over its picture: whether the keyboard goes there, or the picture is only to look at. From the
/// viewer of 7547. It takes no clicks. Main thread.
final class SessionNotice: NSTextField {
    static func words(locked: Bool, offConsole: Bool, paired: Bool) -> String? {
        if offConsole { return "Another session is active · View only" }
        guard locked else { return nil }
        return paired ? "Mac locked · Keyboard and mouse" : "Mac locked · View only"
    }

    convenience init() {
        self.init(labelWithString: "")
        drawsBackground = true
        backgroundColor = .windowBackgroundColor
        translatesAutoresizingMaskIntoConstraints = false
    }

    /// Below the controls' place, at the top centre of `container`; gone with nothing to say.
    func show(_ words: String?, in container: NSView?) {
        guard let words, let container else { return removeFromSuperview() }
        stringValue = "  \(words)  "
        guard superview !== container || container.subviews.last !== self else { return }
        removeFromSuperview()
        container.addSubview(self, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([centerXAnchor.constraint(equalTo: container.centerXAnchor),
                                     topAnchor.constraint(equalTo: container.topAnchor, constant: 64)])
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
