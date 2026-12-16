import Foundation

// Taken once and never updated, so a variant or flag cannot change in front of the user.
struct ExperimentsSession: Equatable {
    let deviceID: String?
    let remoteConfig: DetourRemoteConfig?
    let attributes: DeviceAttributes
}

struct SessionReadiness {
    var deviceIDRead: Bool
    var configRead: Bool
    var hasConfig: Bool
    var fetchSettled: Bool
    var firstLaunchBudgetElapsed: Bool
    var refreshBudgetElapsed: Bool
    var storageDeadlineElapsed: Bool
}

enum SessionTiming {
    static let storageDeadline: TimeInterval = 3
    static let defaultFirstLaunchTimeout: TimeInterval = 0.4
    static let defaultRefreshTimeout: TimeInterval = 0
    // Without a cap, a large budget and a hanging fetch would keep the app waiting for good.
    static let maxNetworkWait: TimeInterval = 10

    static func clamp(_ requested: TimeInterval) -> TimeInterval {
        guard !requested.isNaN else { return 0 }
        return min(max(0, requested), maxNetworkWait)
    }
}

// A session needs the device ID and the cached config, so both reads come before the fetch.
// The storage deadline ends that wait when storage does not answer.
func isSessionReady(_ readiness: SessionReadiness) -> Bool {
    if !readiness.deviceIDRead || !readiness.configRead {
        return readiness.storageDeadlineElapsed
    }
    if readiness.fetchSettled { return true }
    return readiness.hasConfig ? readiness.refreshBudgetElapsed : readiness.firstLaunchBudgetElapsed
}
