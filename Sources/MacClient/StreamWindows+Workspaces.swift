import AppKit
import StreamProtocol

/// Workspaces: what is open here, kept by a name and opened again (Workspace).
extension StreamWindows {
    private static func screen(_ index: Int) -> NSScreen? { NSScreen.screens.indices.contains(index) ? NSScreen.screens[index] : NSScreen.main }

    private static func placement(_ window: NSWindow) -> DisplayPlacement? {
        guard let screen = window.screen else { return nil }
        return DisplayPlacement(frame: window.frame, in: screen.visibleFrame, screen: NSScreen.screens.firstIndex(of: screen) ?? 0)
    }

    private static func put(_ window: NSWindow?, _ place: DisplayPlacement?) {
        guard let window, let place, let screen = screen(place.screen) else { return }
        window.setFrame(place.frame(in: screen.visibleFrame), display: true)
    }

    private func window(showing display: (DisplayInfo) -> Bool) -> StreamWindow? {
        client.hostDisplays.first(where: display).flatMap { window(of: .window(DesktopWindow.id(display: $0.id))) }
    }

    /// Back to front, as windows open again.
    func workspaceNow() -> Workspace {
        let entries = NSApp.orderedWindows.reversed().compactMap { window -> WorkspaceEntry? in
            guard let window = window as? StreamWindow, self.window(of: window.source) === window, case .window(let id) = window.source,
                  let info = client.windows.first(where: { $0.id == id }), let screen = window.screen ?? NSScreen.main else { return nil }
            return WorkspaceEntry(window: info, frame: window.frame, in: screen.visibleFrame,
                                  screen: NSScreen.screens.firstIndex(of: screen) ?? 0, minimized: window.isMiniaturized)
        }
        var placements: [UInt32: DisplayPlacement] = [:]
        for display in client.addedDisplays { placements[display.slot] = window { $0.added == display.slot }.flatMap(Self.placement) }
        return Workspace(entries: entries, displays: client.addedDisplays, fitted: fittedDisplays, placements: placements,
                         desktop: window { $0.id == DisplayInfo.virtualDesktop }.flatMap(Self.placement))
    }

    /// Opens what it has that the other Mac still has; what else is open stays. Its added displays come first, each in its place
    /// once it is up.
    func openWorkspace(_ workspace: Workspace) {
        guard client.connected, !client.hostLocked else { return }
        if client.hostAddsDisplays, client.addedDisplays != workspace.displays {
            fittedDisplays = workspace.fitted
            placesComing = workspace.placements
            client.add(workspace.displays)
        }
        if workspace.desktop != nil, client.hostVirtualDesktop {
            chooseDesktopSize(DesktopSize.current)
            Self.put(window { $0.id == DisplayInfo.virtualDesktop }, workspace.desktop)
        }
        for display in client.addedDisplays { Self.put(window { $0.added == display.slot }, workspace.placements[display.slot]) }
        var used = Set<UInt32>()
        for entry in workspace.entries {
            guard let id = entry.match(client.windows), used.insert(id).inserted, let screen = Self.screen(entry.screen) else { continue }
            open(.window(id))
            let window = window(of: .window(id))
            window?.setFrame(entry.frame(in: screen.visibleFrame), display: true)
            if entry.minimized { window?.miniaturize(nil) }
        }
    }

    /// An added display's window just opened: in its place in the workspace that asked for it.
    func placeAdded(_ display: DisplayInfo) {
        guard let slot = display.added else { return }
        Self.put(window { $0.added == slot }, placesComing.removeValue(forKey: slot))
    }

    /// The window in front, for a question on it alone: a question for the whole app, left on another screen, holds every window.
    var front: StreamWindow? {
        NSApp.orderedWindows.lazy.compactMap { $0 as? StreamWindow }.first { self.window(of: $0.source) === $0 && !$0.isMiniaturized }
    }

    /// Asks for a name and keeps what is open under it.
    func saveWorkspace() {
        guard let window = front else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Save This Workspace"
        alert.informativeText = "The windows open now and their places. A name already used is replaced."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .alertFirstButtonReturn, self.client.connected else { return }
            let name = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            if !name.isEmpty { Workspace.save(self.workspaceNow(), named: name, of: self.client.macName) }
        }
    }
}
