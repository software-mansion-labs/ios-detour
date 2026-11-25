import Detour
import Foundation

protocol ExperimentsStorage: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String, forKey key: String)
    func removeValue(forKey key: String)
}

final class UserDefaultsExperimentsStorage: ExperimentsStorage {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func set(_ value: String, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    func removeValue(forKey key: String) {
        defaults.removeObject(forKey: key)
    }
}

// Detour owns the device ID: this module only reads it through `Detour.deviceID()` and never
// writes `Detour_deviceId`, so both SDKs send the same ID for one device.
@MainActor
final class DeviceIDSource {
    private let readDetourID: @MainActor () -> String
    private var id: String?
    private var persisted = false

    init(readDetourID: @escaping @MainActor () -> String = { Detour.deviceID() }) {
        self.readDetourID = readDetourID
    }

    func resolve() -> String {
        if let id { return id }
        let detourID = readDetourID()
        if Self.isGUID(detourID) {
            id = detourID.lowercased()
            persisted = true
        } else {
            ExperimentsLogger.warnOnceInDev(
                "device-id-owned-by-detour",
                "Detour returned no valid device ID, so the device ID lives in memory for this launch, " +
                    "and its exposures will not join the events Detour logs for this device."
            )
            id = generateUUID()
            persisted = false
        }
        return id!
    }

    // An ID that lives only in memory is never returned.
    var persistedID: String? {
        persisted ? id : nil
    }

    static func isGUID(_ value: String) -> Bool {
        value.range(
            of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }
}
