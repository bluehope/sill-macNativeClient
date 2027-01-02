import Foundation
import StreamProtocol

/// Displays a Mac client adds to this Mac (kind 203): each at Retina and a size of its own, one of the Desktop's stops while
/// it is there, so the client shows it in a window of its own. They belong to the device that asked last. They stay 30 s after
/// it leaves, so a network that went away for a moment moves no window. Main actor.
@MainActor
final class AddedDisplays {
    private static let grace: TimeInterval = 30

    private let displays: SillDisplays
    /// The displays changed: the catalog looks at them again.
    private let changed: () async -> Void
    private var owner: ObjectIdentifier?
    private var wanted: [AddedDisplay] = []
    private var leaving: Task<Void, Never>?
    private var working = false, workAgain = false

    init(displays: SillDisplays, changed: @escaping () async -> Void) {
        (self.displays, self.changed) = (displays, changed)
        for slot in SillDisplayRole.slots {
            // macOS removed it on its own (a sleep can): made again only when the device asks again.
            displays.onLost[.auxiliary(slot)] = { [weak self] in
                self?.wanted.removeAll { $0.slot == slot }
                Task { await changed() }
            }
        }
    }

    /// The slot whose display `id` is; nil for any other display.
    func slot(of id: UInt32) -> UInt32? { SillDisplayRole.slots.first { displays.display(.auxiliary($0))?.displayID == id } }

    func request(_ list: [AddedDisplay], from device: ObjectIdentifier) {
        guard AddedDisplay.valid(list) else { return }
        leaving?.cancel()
        (owner, wanted) = (device, list)
        apply()
    }

    func deviceLeft(_ device: ObjectIdentifier) {
        guard owner == device, !wanted.isEmpty else { return }
        leaving?.cancel()
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.grace))
            if !Task.isCancelled { self?.removeAll() }
        }
    }

    func removeAll() {
        (owner, wanted) = (nil, [])
        apply()
    }

    private func apply() {
        if working { workAgain = true; return }
        working = true
        Task {
            repeat {
                workAgain = false
                await applyOnce()
            } while workAgain
            working = false
        }
    }

    private func applyOnce() async {
        var did = false
        for slot in SillDisplayRole.slots {
            let role = SillDisplayRole.auxiliary(slot), now = displays.display(role)
            guard let want = wanted.first(where: { $0.slot == slot }) else {
                if now != nil { displays.remove(role); did = true }
                continue
            }
            let size = VirtualDisplay.ModeSize(width: want.width / 2, height: want.height / 2)
            if let now, now.widthPt == size.width, now.heightPt == size.height { continue }
            do {
                let display = try displays.auxiliary(slot, size: size)
                let up = await displays.waitUntilUp(display, as: role, mayMake: { false })
                guard up.online, up.shares == nil, displays.display(role) === display else { throw CancellationError() }
                _ = await displays.waitUntilListed(display, as: role)
                did = true
            } catch {
                print("Added display \(slot): \(want.width)×\(want.height) px could not be made (\(error)).")
                // A size refused in place leaves the display as it was.
                if now == nil { displays.remove(role); wanted.removeAll { $0.slot == slot } }
                did = true
            }
        }
        if did { await changed() }
    }
}
