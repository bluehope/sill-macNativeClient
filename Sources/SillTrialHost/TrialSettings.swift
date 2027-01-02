import Foundation
import SillHostCore
import StreamProtocol

/// What devices set on this Host, kept over a restart in its own defaults: each change laid over those before it, field by field
/// as it came, so a field a later version adds is kept with no word here. Sill.app keeps its own (HostSettings).
@MainActor final class TrialSettings {
    private static let key = "deviceSettings"
    private var kept: [String: Any]
    private var config: HostConfig

    init(_ config: HostConfig, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.config = config
        kept = defaults.dictionary(forKey: Self.key) ?? [:]
        if let change = Self.change(kept) { self.config = Self.lay(change, over: config) }
    }
    private let defaults: UserDefaults

    /// This Host's settings as they stand.
    var now: HostConfig { config }

    func take(_ change: HostSettingsChange) -> HostConfig {
        config = Self.lay(change, over: config)
        if let data = try? JSONEncoder().encode(change), var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for passing in ["token", "firstSetup"] { fields[passing] = nil }
            kept.merge(fields) { $1 }
            defaults.set(kept, forKey: Self.key)
        }
        return config
    }

    /// At home and away alike: here both ends are a desk's Macs (Engine).
    private static func lay(_ change: HostSettingsChange, over config: HostConfig) -> HostConfig { config.applying(change).applyingAway(change) }

    private static func change(_ fields: [String: Any]) -> HostSettingsChange? {
        guard !fields.isEmpty, let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
        return try? JSONDecoder().decode(HostSettingsChange.self, from: data)
    }
}
