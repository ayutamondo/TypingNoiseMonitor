import Foundation

final class CalibrationStore {
    private let defaults: UserDefaults
    private let key = "keyboardProfiles.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadProfiles() -> [String: KeyboardProfile] {
        guard let data = defaults.data(forKey: key),
              let profiles = try? JSONDecoder().decode([String: KeyboardProfile].self, from: data) else {
            return [:]
        }
        return profiles
    }

    func save(_ profile: KeyboardProfile) {
        var profiles = loadProfiles()
        profiles[profile.deviceID] = profile
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: key)
        }
    }

    func remove(deviceID: String) {
        var profiles = loadProfiles()
        profiles.removeValue(forKey: deviceID)
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: key)
        }
    }

}
