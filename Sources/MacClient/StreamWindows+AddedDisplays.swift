import AppKit
import Combine
import StreamProtocol

extension AddedDisplay {
    /// At a window's pixels, its shape kept until a side reaches what the other Mac can make at Retina. From the viewer of 7547:
    /// a smaller mode may come up at one pixel a point only, and a display beside another needs 1280 pixels across.
    func fitted(to pixels: CGSize) -> AddedDisplay? {
        guard pixels.width.isFinite, pixels.height.isFinite, pixels.width >= 1, pixels.height >= 1 else { return nil }
        let wide = pixels.width >= pixels.height, least = (width: wide ? 1600 : 1280, height: wide ? 1080 : 1600)
        let scale = min(5120 / pixels.width, 2880 / pixels.height,
                        max(1, CGFloat(least.width) / pixels.width, CGFloat(least.height) / pixels.height))
        func side(_ pixels: CGFloat, _ least: Int, _ most: CGFloat) -> Int { max(least, Int((min(most, pixels * scale) / 4).rounded()) * 4) }
        return AddedDisplay(slot: slot, width: side(pixels.width, least.width, 5120), height: side(pixels.height, least.height, 2880))
    }
}

/// An added display at its window's size, followed as the window is resized.
extension StreamWindows {
    private func display(shownIn window: NSWindow) -> AddedDisplay? {
        guard let window = window as? StreamWindow, case .window(let id) = window.source, let shown = DesktopWindow.display(of: id),
              let slot = client.hostDisplays.first(where: { $0.id == shown })?.added else { return nil }
        return client.addedDisplays.first { $0.slot == slot }
    }

    func setFits(_ fits: Bool, slot: UInt32) {
        if fits { fittedDisplays.insert(slot) } else { fittedDisplays.remove(slot) }
        guard fits, let window = NSApp.windows.first(where: { display(shownIn: $0)?.slot == slot }) else { return }
        fitDisplay(window)
    }

    /// Once a drag of the window's edge has ended and its size kept for a quarter of a second.
    func fitDisplay(_ window: NSWindow) {
        guard let slot = display(shownIn: window)?.slot, fittedDisplays.contains(slot) else { return }
        fitting?.cancel()
        let work = DispatchWorkItem { [weak self, weak window] in
            guard let self, let window, !window.inLiveResize, let now = self.display(shownIn: window), self.fittedDisplays.contains(now.slot),
                  let view = window.contentView, let next = now.fitted(to: view.convertToBacking(view.bounds).size), next != now else { return }
            self.client.addDisplay(CGSize(width: next.width, height: next.height), slot: next.slot)
        }
        fitting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }
}

/// The displays added to the other Mac in a small window: each one's size, priority and removal, and a new one. Its menus are
/// the Displays menu's own. From the viewer of 7547. Main thread.
final class DisplayPanel: NSObject {
    private let client: StreamClient
    private let menus: () -> StatusMenu?
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: true)
    private var changes: [AnyCancellable] = []

    init(client: StreamClient, menus: @escaping () -> StatusMenu?) {
        (self.client, self.menus) = (client, menus)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.center()
        changes = [client.$addedDisplays.sink { [weak self] _ in DispatchQueue.main.async { self?.fill() } },
                   client.$connected.sink { [weak self] connected in if !connected { self?.panel.close() } }]
    }

    func show() {
        fill()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func fill() {
        guard client.connected, let menus = menus() else { return }
        panel.title = "Displays on \(client.macName)"
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.addArrangedSubview(NSTextField(labelWithString: "Displays added here: \(client.addedDisplays.count) of \(AddedDisplay.limit)"))
        let rows = NSMenu()
        menus.addedDisplayItems(into: rows)
        for row in rows.items {
            guard let menu = row.submenu else { continue }
            row.submenu = nil
            let button = NSPopUpButton(frame: .zero, pullsDown: true)
            let title = NSMenuItem(title: row.attributedTitle?.string ?? row.title, action: nil, keyEquivalent: "")
            menu.insertItem(title, at: 0)
            button.menu = menu
            stack.addArrangedSubview(button)
        }
        panel.contentView = stack
        let size = stack.fittingSize
        panel.setContentSize(NSSize(width: max(380, size.width), height: size.height))
    }
}
