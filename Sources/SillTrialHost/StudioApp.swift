import AppKit
import SwiftUI

@MainActor final class StudioDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = StudioModel()
    private let popover = NSPopover()
    private var item: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        item.button?.title = " Preview"
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: Dashboard(model: model))
        popover.contentSize = NSSize(width: 364, height: 580)
        model.updated = { [weak self] in
            self?.refresh()
            self?.printPairingCode()
        }
        refresh()
        let events = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            events.addObserver(self, selector: #selector(hidePrivateInfo), name: event, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(hidePrivateInfo),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        if CommandLine.arguments.contains("--start-host") { model.start() }
        if !CommandLine.arguments.contains("--standby") { show() }
    }

    /// `--print-pairing-code`: this launch opens one pairing and prints its code, for a Mac with no screen to read it on. Only
    /// who starts the app gets its output (`open --stdout`), and the code is written nowhere else.
    private lazy var printsCode = CommandLine.arguments.contains("--print-pairing-code")
    private var askedForCode = false
    private func printPairingCode() {
        guard printsCode, model.state.ready else { return }
        if !askedForCode { askedForCode = true; model.send(.pair) }
        guard !model.state.pin.isEmpty else { return }
        printsCode = false
        print(model.state.pin)
        fflush(stdout)
    }

    private func refresh() {
        let icon = (model.conflict || model.state.needsInputPermission) ? "exclamationmark.triangle" :
            (model.state.online > 0 ? "display.2" : (model.state.ready ? "macstudio.fill" : "macstudio"))
        let button = item?.button
        button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: Trial.name)
            ?? NSImage(systemSymbolName: "display", accessibilityDescription: Trial.name)
        button?.toolTip = "\(Trial.name) · \(model.state.statusLine)"
    }
    private func show() {
        guard let button = item?.button, !popover.isShown else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.sharingType = .none
    }
    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil) } else { show() }
    }
    @objc private func hidePrivateInfo(_ note: Notification) {
        model.send(.cancel)
        popover.performClose(nil)
    }
    func popoverDidClose(_ notification: Notification) { model.confirmation = nil }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.terminate()
    }
}

@main
struct StudioApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.dropFirst().first == "--studio-engine" {
            // No standalone engine on accidental invocation or with a terminal as stdin.
            var peer = sockaddr_un()
            var length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let result = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getpeername(STDIN_FILENO, $0, &length)
                }
            }
            guard result == 0, peer.sun_family == AF_UNIX else { exit(2) }
            setvbuf(stdout, nil, _IOLBF, 0)   // the log has each line as it is said
            app.setActivationPolicy(.accessory)   // no Dock icon, and its Open panel can take the keys
            let engine = Engine()
            app.delegate = engine
            withExtendedLifetime(engine) { app.run() }
        } else {
            app.setActivationPolicy(.accessory)
            let delegate = StudioDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}
