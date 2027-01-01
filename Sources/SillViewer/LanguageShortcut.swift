import Carbon
import AppKit

/// Narrow fallback for a focused stream when the optional system tap is absent.
/// No global key monitor. The registration ends at keyboard release.
final class LanguageShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private var pressed = false
    private var binding: InputBinding?
    private static let signature: OSType = 0x53494c4c

    init(action: @escaping () -> Void) { self.action = action }

    func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        hotKey = nil
        pressed = false
        binding = nil
    }

    func start(_ shortcut: InputBinding) {
        guard binding != shortcut else { return }
        stop()
        var types = [kEventHotKeyPressed,kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                       EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                       nil, &key) == noErr, key.signature == LanguageShortcut.signature, key.id == 1
            else { return OSStatus(eventNotHandledErr) }
            let instance = Unmanaged<LanguageShortcut>.fromOpaque(context).takeUnretainedValue()
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if down && !instance.pressed { instance.action() }
            instance.pressed = down
            return noErr
        }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr, RegisterEventHotKey(UInt32(shortcut.key), shortcut.carbonFlags,
            EventHotKeyID(signature:Self.signature, id:1), GetApplicationEventTarget(), 0, &hotKey) == noErr
        else { stop(); return }
        binding = shortcut
    }
    deinit { stop() }
}
