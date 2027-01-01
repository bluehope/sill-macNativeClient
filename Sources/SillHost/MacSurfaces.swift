import Foundation
import Network
import ScreenCaptureKit
import StreamProtocol

/// Single owner on the isolated CLI. Displays survive occlusion, captures do not.
/// No catalog display identifier from a client is ever used for capture or input.
@MainActor
final class MacSurfaces {
    private final class Channel {
        let spec: MacSurface
        let capture = WindowCapture()
        let flow = StreamServer.SurfaceFlow()
        var nextRepair = 0.0
        var sentKey = false
        var encoder: HEVCEncoder?
        var starting: Task<Void, Never>?
        init(_ spec: MacSurface) { self.spec = spec }
    }

    private var color = StudioColor.c420

    // Match the active SDR encoder. Changing the format keeps display ownership,
    // geometry and slot identities intact, including hidden displays.
    func useColor(_ next: StudioColor) {
        guard color != next else { return }
        color = next
        guard let owner else { return }
        for entry in Array(running.values) {
            entry.starting?.cancel()
            launch(entry.spec, owner, replacing: entry, retry: false)
        }
    }

    private var owner: NWConnection?
    private let displays: SillDisplays
    private var running: [UInt64: Channel] = [:]
    private let server: StreamServer
    private var catalog: WindowCatalog { displays.catalog }
    init(_ server: StreamServer, _ displays: SillDisplays) {
        self.server = server
        self.displays = displays
        for slot in SillDisplayRole.slots {
            displays.onLost[.auxiliary(slot)] = { [weak self] in
                guard let self, let entry = self.running.values.first(where: { $0.spec.slot == slot }) else { return }
                self.failed(entry)
            }
        }
    }

    func clear(_ id: ObjectIdentifier? = nil) {
        if let id, owner.map(ObjectIdentifier.init) != id { return }
        owner = nil
        for key in Array(running.keys) { stop(key) }
        for slot in SillDisplayRole.slots { displays.remove(.auxiliary(slot)) }
    }

    private func stop(_ key: UInt64) {
        guard let entry = running.removeValue(forKey: key) else { return }
        entry.starting?.cancel()
        Task {
            await entry.starting?.value
            await Self.retire(entry)
        }
    }

    private static func retire(_ entry: Channel) async {
        await entry.capture.stop()
        entry.capture.onFrame = nil
        entry.encoder = nil
    }

    func bounds(slot: UInt32, from peer: NWConnection) -> CGRect? {
        guard owner === peer, let display = displays.display(.auxiliary(slot)), display.hasRequestedMode,
              running[1 << 32 | UInt64(slot)]?.encoder != nil else { return nil }
        return display.bounds
    }

    func repair(_ spec: MacSurface, from peer: NWConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard owner === peer, let channel = running[spec.key], channel.spec == spec,
              now >= channel.nextRepair else { return }
        channel.nextRepair = now + 0.4
        channel.encoder?.requestKeyframe()
    }

    func update(_ wanted: [MacSurface], from peer: NWConnection, active: StreamSource) {
        guard MacSurface.valid(wanted), owner == nil || owner === peer else { return }
        if wanted.isEmpty { clear(); return }
        owner = peer
        let visible = wanted.filter { $0.visible && ($0.window.map { StreamSource.window($0) != active } ?? true) }
        for (key, entry) in running where !visible.contains(entry.spec) { stop(key) }
        for slot in SillDisplayRole.slots where displays.exists(.auxiliary(slot)) {
            if !wanted.contains(where: { $0.slot == slot }) {
                displays.remove(.auxiliary(slot))
            }
        }
        for spec in visible where running[spec.key] == nil {
            launch(spec, peer)
        }
    }

    // A successful SCStream start can be followed by no frame at all. Give a
    // display one fresh capture, keeping its display ID and the other channels.
    // The first independent picture ends this check, including on a still desktop.
    private func launch(_ spec: MacSurface, _ peer: NWConnection, replacing prior: Channel? = nil, retry: Bool = false) {
        let entry = Channel(spec)
        running[spec.key] = entry
        entry.starting = Task { [weak self, weak entry] in
            if let prior {
                await prior.starting?.value
                await Self.retire(prior)
            }
            guard let self, let entry else { return }
            defer { entry.starting = nil }
            guard !Task.isCancelled, self.running[spec.key] === entry, self.owner === peer else { return }
            do {
                try await self.start(entry, peer)
                guard spec.slot != nil, !entry.sentKey else { return }
                try await Task.sleep(for: .seconds(2))
                guard self.running[spec.key] === entry, self.owner === peer, !entry.sentKey else { return }
                if !retry {
                    print("Surface capture: retry before first key")
                    self.launch(spec, peer, replacing: entry, retry: true)
                } else {
                    print("Surface capture: no key after retry")
                    self.failed(entry)
                }
            } catch {
                if self.running[spec.key] === entry { self.failed(entry) }
            }
        }
    }

    private func failed(_ entry: Channel, keepDisplay: Bool = false) {
        guard running[entry.spec.key] === entry else { return }
        stop(entry.spec.key)
        if !keepDisplay, let slot = entry.spec.slot { displays.remove(.auxiliary(slot)) }
        if let owner {
            server.send(StreamMessage(kind: .macSurfaces, timestamp: 0, isKeyframe: false,
                                      payload: Wire.encode(entry.spec)), to: owner)
        }
    }

    private func start(_ entry: Channel, _ peer: NWConnection) async throws {
        let spec = entry.spec
        let filter: SCContentFilter, width: Int, height: Int, of: CaptureAsk.Of
        if let slot = spec.slot {
#if SILL_DUAL_TRACE
            LabTrace.emit("startSide", UInt64(spec.width))
#endif
            let role = SillDisplayRole.auxiliary(slot)
            let size = VirtualDisplay.ModeSize(width: spec.width / 2, height: spec.height / 2)
            let display: VirtualDisplay
            do {
                display = try displays.auxiliary(slot, size: size)
            } catch {
                // A refused resize leaves the old mode usable. Keep the slot until
                // the owner drops it or explicitly requests another configuration.
                failed(entry, keepDisplay: displays.exists(role))
                return
            }
            // One display per slot. A number collision must not create an extra display.
            let up = await displays.waitUntilUp(display, as: role, mayMake: { false })
            guard !Task.isCancelled, up.online, up.shares == nil,
                  displays.display(role) === display else { throw CancellationError() }
#if SILL_DUAL_TRACE
            LabTrace.emit("modeReady", UInt64(spec.width))
#endif
            guard let screen = await displays.waitUntilListed(display, as: role),
                  !Task.isCancelled, displays.display(role) === display, display.hasRequestedMode else {
                throw CancellationError()
            }
            filter = SCContentFilter(display: screen, excludingApplications: catalog.ownApplication.map { [$0] } ?? [], exceptingWindows: [])
            width = spec.width
            height = spec.height
            of = .desktop(display: display.displayID, sills: true)
        } else {
            guard let id = spec.window, let window = catalog.window(id: id), window.frame.width >= 32, window.frame.height >= 32 else {
                throw CancellationError()
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = min(2, 5120 / window.frame.width, 2880 / window.frame.height)
            width = max(64, Int(scale * window.frame.width) & ~1)
            height = max(64, Int(scale * window.frame.height) & ~1)
            of = .window(display: nil, sills: false)
        }
        try Task.checkCancellation()
        let fps = spec.slot == nil ? 10 : (spec.motion ? 45 : 20)
        func makeEncoder(_ mode: StudioColor) throws -> HEVCEncoder {
            try HEVCEncoder(width: width, height: height, fps: fps,
                            bitrate: spec.slot == nil ? 3_000_000 : 14_000_000,
                            prioritizeSpeed: spec.motion, quiet: true, color: mode)
        }
        var mode = color
        let encoder: HEVCEncoder
        do {
            encoder = try makeEncoder(mode)
        } catch {
            guard mode != .c420 else { throw error }
            mode = .c420
            encoder = try makeEncoder(mode)
        }
#if SILL_DUAL_TRACE
        LabTrace.emit("encoderReady", UInt64(width))
#endif
        entry.encoder = encoder
        encoder.onEncoded = { [weak self, weak entry] data, key, sets, note in
            Task { @MainActor in
                guard let self, let entry, self.running[spec.key] === entry, self.owner === peer else { return }
                if key, sets != nil { entry.sentKey = true }
                let packet = SurfacePacket(key: spec.key, config: sets?.encoded() ?? Data(), frame: data)
                let message = StreamMessage(kind: .macSurfaceFrame, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: key, payload: packet.encode())
#if SILL_DUAL_TRACE
                LabTrace.emit("sideWire", note.traceID, message.timestamp, spec.width)
#endif
                self.server.sendSurface(message, to: peer, flow: entry.flow) { [weak encoder = entry.encoder] in encoder?.requestKeyframe() }
            }
        }
#if SILL_DUAL_TRACE
        entry.capture.onFrame = { [weak encoder] buffer, pts in
            let id = DispatchTime.now().uptimeNanoseconds
            LabTrace.emit("side", id, 0, spec.width)
            encoder?.encode(buffer, pts: pts, traceID: id)
        }
#else
        entry.capture.onFrame = { [weak encoder] buffer, pts in encoder?.encode(buffer, pts: pts) }
#endif
        let ended: () -> Void = { [weak self, weak entry] in
            Task { @MainActor in if let entry { self?.failed(entry) } }
        }
        entry.capture.onStopped = { _ in ended() }
        encoder.onHung = ended
        try await entry.capture.start(filter: filter, width: width, height: height, fps: fps,
                                      sillsDisplay: spec.slot != nil, showsCursor: spec.slot != nil, color: mode, of: of, again: false)
        try Task.checkCancellation()
#if SILL_DUAL_TRACE
        LabTrace.emit("streamReady", UInt64(width))
#endif
        try entry.capture.commit()
    }
}
