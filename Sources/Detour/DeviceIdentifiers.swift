import CryptoKit
import Foundation

/// `advertising_id` in Detour requests.
struct AdvertisingID: Codable, Equatable {
    let id: String
    let type: String

    static func idfa(_ id: String) -> AdvertisingID {
        AdvertisingID(id: id, type: "idfa")
    }
}

/// The identifiers the SDK may send now, after the consent gate and the provider's own checks.
struct DeviceIdentifiers: Equatable {
    static let advertisingIDField = "advertising_id"
    static let idfvField = "idfv"

    var advertisingID: AdvertisingID?
    var idfv: String?
    /// Fields the SDK cannot know now (the gate waits, no `sdk/config` yet), so the server keeps
    /// what it has. A field that is nil and not listed here is known to be absent and is cleared.
    var unknownFields: Set<String> = []

    static let none = DeviceIdentifiers()

    /// Each identifier the SDK has, as its JSON value, by request field name.
    var encodedFields: [String: Data] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var fields: [String: Data] = [:]
        fields[Self.advertisingIDField] = advertisingID.flatMap { try? encoder.encode($0) }
        fields[Self.idfvField] = idfv.flatMap { try? encoder.encode($0) }
        return fields
    }
}

/// Sends identifiers that appear, change or go away after the first deferred match to
/// `sdk/device-identifiers`. One request at a time; a field goes out only when it differs from
/// what the server last answered for, so most launches send nothing. A send that failed is tried
/// again while the app stays on the screen.
@MainActor
final class DeviceIdentifiersReporter {
    typealias Send = (_ body: [String: Any]) async -> Bool

    // Holds hashes, not the identifiers, and the device ID they were sent for: UserDefaults come
    // back from a backup but the device ID does not, so a restored install sends them again.
    private struct Sent: Codable {
        let deviceID: String
        var hashes: [String: String]
    }

    private static let key = "Detour_sentDeviceIdentifiers"

    // The backend waits for a late IDFA only for a while before the install postback, so a failed
    // send is tried again on this visit, with a growing gap, about 2 min in all. The next visit
    // starts again.
    static let retryDelays: [UInt64] = [2, 4, 8, 16, 32, 64].map { $0 * 1_000_000_000 }

    private let defaults: UserDefaults
    private let canSend: () -> Bool
    private let current: () -> DeviceIdentifiers
    private let deviceID: () -> String
    private let send: Send
    private let isActive: () -> Bool
    private let retryDelays: [UInt64]
    private var isSending = false
    private var needsAnotherSync = false
    private var retryCount = 0
    private var retryTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        canSend: @escaping () -> Bool,
        current: @escaping () -> DeviceIdentifiers,
        deviceID: @escaping () -> String,
        send: @escaping Send,
        isActive: @escaping () -> Bool,
        retryDelays: [UInt64] = DeviceIdentifiersReporter.retryDelays
    ) {
        self.defaults = defaults
        self.canSend = canSend
        self.current = current
        self.deviceID = deviceID
        self.send = send
        self.isActive = isActive
        self.retryDelays = retryDelays
    }

    // After the first match, so the server has the install to attach them to; only as `mmp`,
    // because the server keeps nothing from `core`.
    static func canSend(isStarted: Bool, isMatchInFlight: Bool, isFirstLaunch: Bool, sdkPackage: SdkPackage) -> Bool {
        isStarted && !isMatchInFlight && !isFirstLaunch && sdkPackage == .mmp
    }

    func sync() {
        guard !isSending else {
            needsAnotherSync = true
            return
        }
        guard canSend() else { return }
        let deviceID = deviceID()
        let sentHashes = loadSent(deviceID: deviceID)
        let identifiers = current()
        let (fields, hashes) = Self.changes(
            current: identifiers.encodedFields, unknown: identifiers.unknownFields, sentHashes: sentHashes
        )
        guard !fields.isEmpty else { return }

        isSending = true
        var body = fields
        body["device_id"] = deviceID
        Task {
            // Stored also after a rejection, so a value the server will not take is not sent on every launch.
            let isAnswered = await send(body)
            if isAnswered {
                save(Sent(deviceID: deviceID, hashes: hashes))
            }
            isSending = false
            if needsAnotherSync {
                needsAnotherSync = false
                sync()
            } else if !isAnswered {
                retryLater()
            }
        }
    }

    /// Called when the app comes to the screen: retries start again from the first delay.
    func startVisit() {
        retryCount = 0
        sync()
    }

    /// Called when the app leaves the screen.
    func stopRetries() {
        retryTask?.cancel()
        retryTask = nil
    }

    private func retryLater() {
        guard retryTask == nil, isActive(), retryCount < retryDelays.count else { return }
        let delay = retryDelays[retryCount]
        retryCount += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            self.sync()
        }
    }

    /// Called once the server answered the first match: the identifiers it carried are on the
    /// server, so the next sync does not send them again.
    func markSent(_ identifiers: DeviceIdentifiers, deviceID: String) {
        let hashes = Self.changes(current: identifiers.encodedFields, unknown: [], sentHashes: [:]).hashes
        guard !hashes.isEmpty else { return }
        save(Sent(deviceID: deviceID, hashes: loadSent(deviceID: deviceID).merging(hashes) { _, new in new }))
    }

    /// The fields to send (a value, or `NSNull` to clear one sent before) and the hashes to store
    /// once the server answered. An unknown field keeps its hash, so it is neither sent nor cleared.
    static func changes(
        current: [String: Data], unknown: Set<String>, sentHashes: [String: String]
    ) -> (fields: [String: Any], hashes: [String: String]) {
        var fields: [String: Any] = [:]
        var hashes: [String: String] = [:]
        for (name, data) in current {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            hashes[name] = hash
            if sentHashes[name] != hash {
                fields[name] = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            }
        }
        for (name, sentHash) in sentHashes where current[name] == nil {
            if unknown.contains(name) {
                hashes[name] = sentHash
            } else {
                fields[name] = NSNull()
            }
        }
        return (fields, hashes)
    }

    private func loadSent(deviceID: String) -> [String: String] {
        guard let data = defaults.data(forKey: Self.key),
              let sent = try? JSONDecoder().decode(Sent.self, from: data),
              sent.deviceID == deviceID
        else { return [:] }
        return sent.hashes
    }

    private func save(_ sent: Sent) {
        if let data = try? JSONEncoder().encode(sent) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
