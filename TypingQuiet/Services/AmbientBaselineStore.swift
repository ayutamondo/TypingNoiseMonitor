import Foundation

enum AmbientBaselineStore {
    static let key = "ambientBaselineDB.v2"

    // Earlier versions stored the room level alongside keyboard calibration data.
    private struct LegacyProfile: Decodable {
        let ambientBaselineDB: Double?
    }

    static func load(defaults: UserDefaults = .standard) -> Double? {
        if let value = defaults.object(forKey: key) as? Double, value.isFinite {
            return value
        }
        guard let data = defaults.data(forKey: "keyboardProfiles.v1"),
              let profiles = try? JSONDecoder().decode([String: LegacyProfile].self, from: data),
              let value = profiles["global-keyboard"]?.ambientBaselineDB, value.isFinite else {
            return nil
        }
        defaults.set(value, forKey: key)
        return value
    }
}
