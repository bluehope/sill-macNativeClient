import AppKit

/// The video always owns the entire content rectangle. Tracking the edge on the
/// parent avoids putting an invisible button in front of the remote menu bar.
final class ViewerSurface: NSView {
    let panel = NSVisualEffectView()
    private var edge: NSTrackingArea?
    private var retreat: DispatchWorkItem?
    private var reveal: DispatchWorkItem?
    private var inside = false
    private(set) var pinned = false

    func install(_ stage: PictureView, controls: NSStackView) {
        wantsLayer = true
        panel.material = .hudWindow
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 14
        panel.layer?.masksToBounds = true
        panel.isHidden = true
        for item in [stage, panel, controls] { item.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(stage)
        addSubview(panel, positioned: .above, relativeTo: stage)
        panel.addSubview(controls)
        let preferred = panel.widthAnchor.constraint(equalToConstant: 828)
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: topAnchor),
            stage.bottomAnchor.constraint(equalTo: bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16), preferred,
            controls.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            controls.topAnchor.constraint(equalTo: panel.topAnchor),
            controls.bottomAnchor.constraint(equalTo: panel.bottomAnchor)
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let edge { removeTrackingArea(edge) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .inVisibleRect,
            .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil)
        edge = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard !isHidden, NSEvent.pressedMouseButtons == 0 else { return }
        track(convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) { track(nil) }

    func track(_ point: CGPoint?) {
        let zone = panel.isHidden
            ? CGRect(x: bounds.midX - 110, y: bounds.maxY - 10, width: 220, height: 11)
            : panel.frame.insetBy(dx: -10, dy: -12)
        let near = point.map(zone.contains) ?? false
        guard near != inside else { return }
        inside = near
        reveal?.cancel()
        reveal = nil
        if near {
            retreat?.cancel()
            guard panel.isHidden else { return }
            let job = DispatchWorkItem { [weak self] in self?.show() }
            reveal = job
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: job)
        } else {
            hideLater(0.55)
        }
    }

    func show() {
        guard !isHidden else { return }
        retreat?.cancel()
        panel.isHidden = false
        if !inside { hideLater(3) }
    }

    private func hideLater(_ seconds: Double) {
        retreat?.cancel()
        guard !pinned, !panel.isHidden else { return }
        let job = DispatchWorkItem { [weak self] in
            guard let self, !self.pinned, !self.inside else { return }
            self.panel.isHidden = true
        }
        retreat = job
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: job)
    }

    func pin(_ value: Bool) {
        pinned = value
        if value { show() } else { collapse() }
    }

    func collapse() {
        retreat?.cancel()
        reveal?.cancel()
        inside = false
        panel.isHidden = true
    }
}
