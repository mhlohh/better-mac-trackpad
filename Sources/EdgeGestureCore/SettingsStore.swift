import Foundation

/// Persists `EdgeSettings` as versioned JSON in `UserDefaults`, merging missing keys over defaults
/// so future schema additions never wipe existing preferences.
public final class SettingsStore {
    public static let storageKey = "com.mhlohh.BetterMacTrackpad.settings.v1"

    private let defaults: UserDefaults
    private let key: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(defaults: UserDefaults = .standard, key: String = SettingsStore.storageKey) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> EdgeSettings {
        guard let data = defaults.data(forKey: key) else {
            return EdgeSettings()
        }
        return Self.decodeMergingDefaults(from: data, decoder: decoder)
    }

    public func save(_ settings: EdgeSettings) {
        var normalized = settings
        normalized.normalize()
        guard let data = try? encoder.encode(normalized) else {
            return
        }
        defaults.set(data, forKey: key)
    }

    public static func decodeMergingDefaults(from data: Data, decoder: JSONDecoder = JSONDecoder()) -> EdgeSettings {
        if let decoded = try? decoder.decode(EdgeSettings.self, from: data) {
            var normalized = decoded
            normalized.normalize()
            return normalized
        }

        let base = EdgeSettings()
        guard let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let baseData = try? JSONEncoder().encode(base),
              var merged = (try? JSONSerialization.jsonObject(with: baseData)) as? [String: Any] else {
            return base
        }

        for (k, v) in rawObject where merged[k] != nil {
            merged[k] = v
        }

        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              var result = try? decoder.decode(EdgeSettings.self, from: mergedData) else {
            return base
        }
        result.normalize()
        return result
    }
}
