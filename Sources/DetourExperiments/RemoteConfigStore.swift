import Foundation

enum RemoteConfigFetchCache {
    case `default`
    case noCache
}

/// The result of `DetourExperiments.refreshRemoteConfig()`.
public struct DetourRemoteConfigRefreshResult: Sendable, Equatable {
    /// Whether the cached config changed. It takes effect from the next cold start.
    public let changed: Bool
    /// The config the request returned, if it returned one that could be read.
    public let config: DetourRemoteConfig?
}

@MainActor
final class RemoteConfigStore {
    static let requestTimeout: TimeInterval = 8

    // The key was revoked, or the App lost Experiments or no longer exists. A cached config would
    // keep assigning variants whose exposures the backend rejects, so it is dropped for the defaults.
    private static let accessLostStatuses: Set<Int> = [401, 403, 404]

    private let session: URLSession
    private var storage: ExperimentsStorage?
    private(set) var storageKey = ExperimentsConstants.remoteConfigKey(appID: nil)
    private var memory: DetourRemoteConfig?
    private(set) var fetchSettled = false
    private(set) var storageRead = false
    private var inflight: Task<DetourRemoteConfigRefreshResult, Never>?
    // Consent was withdrawn: a request still in flight must store nothing when it answers.
    private var paused = false
    private var failureStreak = false
    private var listeners: [UUID: () -> Void] = [:]

    init(session: URLSession) {
        self.session = session
    }

    var cached: DetourRemoteConfig? {
        memory
    }

    func subscribe(_ listener: @escaping () -> Void) -> UUID {
        let token = UUID()
        listeners[token] = listener
        return token
    }

    func unsubscribe(_ token: UUID) {
        listeners[token] = nil
    }

    private func notify() {
        for listener in Array(listeners.values) { listener() }
    }

    func bind(appID: String?, storage: ExperimentsStorage) {
        let key = ExperimentsConstants.remoteConfigKey(appID: appID)
        if key != storageKey {
            storageKey = key
            memory = nil
            storageRead = false
        }
        self.storage = storage
        paused = false
        guard !storageRead else { return }
        apply(DetourRemoteConfig.parse(storage.string(forKey: key)))
        storageRead = true
        notify()
    }

    // Until the next `bind`.
    func pause() {
        paused = true
    }

    // Only a newer version replaces the cached config.
    @discardableResult
    func apply(_ incoming: DetourRemoteConfig?) -> Bool {
        guard let incoming else { return false }
        if let memory, incoming.version <= memory.version { return false }
        memory = incoming
        storage?.set(incoming.raw.encodedString(), forKey: storageKey)
        notify()
        return true
    }

    // Returns whether a config was cached. Clears the stored copy even when memory held none.
    @discardableResult
    func clear() -> Bool {
        let hadConfig = memory != nil
        memory = nil
        storage?.removeValue(forKey: storageKey)
        if hadConfig { notify() }
        return hadConfig
    }

    // Notifies even when a config is cached: a launch that waits for a fresh config needs this signal.
    func markFetchSettled() {
        guard !fetchSettled else { return }
        fetchSettled = true
        notify()
    }

    func prefetch(apiKey: String?, appID: String?, cache: RemoteConfigFetchCache) {
        guard !fetchSettled else { return }
        _ = startRefresh(apiKey: apiKey, appID: appID, cache: cache)
    }

    @discardableResult
    func refresh(apiKey: String?, appID: String?, cache: RemoteConfigFetchCache) async -> DetourRemoteConfigRefreshResult {
        await startRefresh(apiKey: apiKey, appID: appID, cache: cache).value
    }

    // For `clearData`: a refresh in flight would write the cache again after the clear.
    func whenRefreshSettles() async {
        _ = await inflight?.value
    }

    private func startRefresh(apiKey: String?, appID: String?, cache: RemoteConfigFetchCache) -> Task<DetourRemoteConfigRefreshResult, Never> {
        if let inflight { return inflight }
        let task = Task { @MainActor () -> DetourRemoteConfigRefreshResult in
            let outcome = await self.request(apiKey: apiKey, appID: appID, cache: cache)
            // Not settled either, so the launch after a later opt-in fetches again.
            if self.paused {
                self.inflight = nil
                return DetourRemoteConfigRefreshResult(changed: false, config: nil)
            }
            // The session of this launch keeps its assignments; the next cold start gets the defaults.
            let changed = outcome.accessLost ? self.clear() : self.apply(outcome.config)
            self.markFetchSettled()
            self.inflight = nil
            return DetourRemoteConfigRefreshResult(changed: changed, config: outcome.config)
        }
        inflight = task
        return task
    }

    private func request(apiKey: String?, appID: String?, cache: RemoteConfigFetchCache) async -> (config: DetourRemoteConfig?, accessLost: Bool) {
        var request = URLRequest(
            url: ExperimentsConstants.remoteConfigURL,
            cachePolicy: cache == .noCache ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy,
            timeoutInterval: Self.requestTimeout
        )
        for (field, value) in ExperimentsConstants.headers(apiKey: apiKey, appID: appID) {
            request.setValue(value, forHTTPHeaderField: field)
        }

        do {
            let session = self.session
            let finalRequest = request
            let (data, response) = try await withTimeout(Self.requestTimeout) {
                try await session.data(for: finalRequest)
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if Self.accessLostStatuses.contains(status) {
                if ExperimentsLogger.isDevBuild {
                    ExperimentsLogger.warn(
                        "Remote config answered \(status): check the API key and App ID, and that Experiments " +
                            "is enabled for the App. Every experiment and flag uses its default from the next launch."
                    )
                }
                failureStreak = false
                return (nil, true)
            }
            guard (200..<300).contains(status) else { return (nil, false) }
            failureStreak = false
            return (DetourJSON.parse(data).flatMap(DetourRemoteConfig.parse), false)
        } catch {
            if !failureStreak, ExperimentsLogger.isDevBuild {
                ExperimentsLogger.warn(
                    "Could not fetch the remote config; using the cached one. (\(error.localizedDescription))"
                )
            }
            failureStreak = true
            return (nil, false)
        }
    }
}

// Has its own time limit, as a request that never answers would make every later refresh join it.
func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw URLError(.timedOut) }
        return result
    }
}
