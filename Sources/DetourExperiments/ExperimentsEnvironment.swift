import Foundation
import os

enum ExperimentsConstants {
    // Keep in step with `DetourConstants.sdkVersion` and both podspecs.
    static let sdkVersion = "1.2.0"
    static let sdkHeaderValue = "detour-experiments-ios/\(sdkVersion)"

    // Hardcoded so that no setting can point an app build at another backend.
    static let baseURL = "https://godetour.dev"
    static let remoteConfigURL = URL(string: "\(baseURL)/api/experiments/remote-config")!
    static let exposuresURL = URL(string: "\(baseURL)/api/experiments/exposures")!
    // Outcomes are Detour App Events, not a Detour Experiments event type.
    static let appEventsURL = URL(string: "\(baseURL)/api/analytics/event")!

    static let exposureOutboxKey = "detour-experiments:event_outbox"
    static let outcomeOutboxKey = "detour-experiments:outcome_outbox"
    static let remoteConfigKeyPrefix = "detour-experiments:remote_config"

    static func remoteConfigKey(appID: String?) -> String {
        guard let appID, !appID.isEmpty else { return remoteConfigKeyPrefix }
        return "\(remoteConfigKeyPrefix):\(appID)"
    }

    static func headers(apiKey: String?, appID: String?) -> [String: String] {
        var headers = ["X-SDK": sdkHeaderValue]
        if let apiKey, !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
        if let appID, !appID.isEmpty { headers["X-App-ID"] = appID }
        return headers
    }
}

enum ExperimentsLogger {
    private static let logger = Logger(subsystem: "com.swmansion.detour", category: "DetourExperiments")
    private static let lock = NSLock()
    private static var warnedIDs = Set<String>()

    static var isDevBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static func warn(_ message: String) {
        logger.log(level: .default, "[Detour:EXPERIMENTS] \(message, privacy: .public)")
    }

    static func error(_ message: String) {
        logger.log(level: .error, "[Detour:EXPERIMENTS] \(message, privacy: .public)")
    }

    static func warnOnceInDev(_ id: String, _ message: String) {
        guard isDevBuild else { return }
        lock.lock()
        let isNew = warnedIDs.insert(id).inserted
        lock.unlock()
        if isNew { warn(message) }
    }

    static func resetForTests() {
        lock.lock()
        warnedIDs = []
        lock.unlock()
    }
}

func nowInMilliseconds() -> Double {
    (Date().timeIntervalSince1970 * 1000).rounded(.down)
}

func generateUUID() -> String {
    UUID().uuidString.lowercased()
}
