import Combine
import Detour
import Foundation
import UIKit

/// The settings of Detour Experiments.
public struct DetourExperimentsConfig {
    /// The API key from the Detour dashboard, the same one `DetourConfig` takes.
    public var apiKey: String
    /// The App ID from the Detour dashboard, the same one `DetourConfig` takes.
    public var appID: String
    /// The experiments and flags the app reads. A declaration missing here logs a warning in debug builds.
    public var registry: [DetourDeclaration]
    /// `false` until the user consents: every experiment returns its control variant, every flag its
    /// default, and nothing is stored, fetched or sent. `setEnabled(true)` starts it later.
    public var enabled: Bool
    /// Variants to use in debug builds, by key. Ignored in release builds.
    public var overrides: [String: String]
    /// Replaces the version read from `CFBundleShortVersionString`, for audience rules on `appVersion`.
    public var appVersion: String?
    /// How long the first launch waits for the remote config, in seconds. 0 to 10.
    public var firstLaunchTimeout: TimeInterval
    /// How long a later launch, which has a cached config, waits for a fresh one, in seconds. 0 to 10.
    public var refreshTimeout: TimeInterval
    /// `false` drops the events of debug builds instead of sending them marked as development events.
    public var devEvents: Bool
    /// Receives every event instead of the Detour backend. Exposures are still sent once per launch.
    public var onLogEvent: ((DetourExperimentEvent) -> Void)?

    public init(
        apiKey: String,
        appID: String,
        registry: [DetourDeclaration] = [],
        enabled: Bool = true,
        overrides: [String: String] = [:],
        appVersion: String? = nil,
        firstLaunchTimeout: TimeInterval = 0.4,
        refreshTimeout: TimeInterval = 0,
        devEvents: Bool = true,
        onLogEvent: ((DetourExperimentEvent) -> Void)? = nil
    ) {
        self.apiKey = apiKey
        self.appID = appID
        self.registry = registry
        self.enabled = enabled
        self.overrides = overrides
        self.appVersion = appVersion
        self.firstLaunchTimeout = firstLaunchTimeout
        self.refreshTimeout = refreshTimeout
        self.devEvents = devEvents
        self.onLogEvent = onLogEvent
    }
}

/// The variant of an experiment for this device.
public struct DetourExperimentResult {
    public let variant: String
    public let payload: [String: DetourJSON]?
    public let source: DetourAssignmentSource
    /// `false` while the variant is a default that the session of this launch may still change.
    public let isResolved: Bool

    let declaration: DetourExperiment
    let owner: DetourExperiments

    /// Logs that the user saw the variant. Called for you when the experiment's exposure is `.auto`.
    @MainActor
    public func logExposure() {
        owner.requestExposure(for: declaration)
    }

    /// Logs a metric of the experiment, against the variant the device has when it is called.
    /// That is the variant of this result, unless the result was read before `isReady`.
    @MainActor
    public func logOutcome(_ metric: String, value: Double? = nil, step: Int? = nil) {
        owner.logOutcome(metric, value: value, step: step, for: declaration)
    }
}

/// The variant of a feature flag for this device.
public struct DetourFlagResult {
    /// Whether the flag is on: any variant but `A`.
    public let isEnabled: Bool
    public let variant: String
    public let payload: [String: DetourJSON]?
    public let source: DetourAssignmentSource
    /// `false` while the variant is a default that the session of this launch may still change.
    public let isResolved: Bool

    let declaration: DetourFlag
    let owner: DetourExperiments

    /// Logs that the user saw the flag. Called for you when the flag's exposure is `.auto`.
    @MainActor
    public func logExposure() {
        owner.requestExposure(for: declaration)
    }
}

/// A/B/n experiments and feature flags, assigned from the remote config of the Detour dashboard.
///
/// Call `start(config:)` once at launch. The variants are fixed for the whole launch once the
/// session starts (`isReady`), so a variant never changes in front of the user. A newer remote
/// config takes effect from the next cold start.
@MainActor
public final class DetourExperiments: ObservableObject {
    public static let shared = DetourExperiments()

    /// `true` once the variants of this launch are known, and while the SDK is disabled.
    @Published public private(set) var isReady = false

    private let storage: ExperimentsStorage
    private let urlSession: URLSession
    private let deviceIDs: DeviceIDSource
    private let isDevBuild: Bool
    private let readAttributes: @MainActor (String?) -> DeviceAttributes
    private let schedule: OutboxScheduler
    let remoteConfig: RemoteConfigStore
    let liveOutboxes = LiveOutboxes()

    private var config: DetourExperimentsConfig?
    private var registeredKeys: Set<String> = []
    private var warnedUnregistered: Set<String> = []
    private var enabled = true
    // A consent choice made before the start. It is the user's, so it wins over `config.enabled`.
    private var enabledBeforeStart: Bool?
    private(set) var session: ExperimentsSession?
    private(set) var sink: EventSink?
    private var sentExposures: Set<String> = []
    private var pendingExposures: [String: DetourDeclaration] = [:]
    private var forcedVariants: [String: String] = [:]
    private var launch: LaunchState?
    private var foregroundObserver: NSObjectProtocol?
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []

    private final class LaunchState {
        var timers: [Task<Void, Never>] = []
        var subscription: UUID?
        var firstLaunchBudgetElapsed = false
        var refreshBudgetElapsed = false
    }

    private convenience init() {
        self.init(
            storage: UserDefaultsExperimentsStorage(),
            // Ephemeral: the default session keeps responses on disk, where `clearData()` cannot reach them.
            urlSession: URLSession(configuration: .ephemeral),
            deviceIDs: DeviceIDSource(),
            isDevBuild: ExperimentsLogger.isDevBuild
        )
    }

    init(
        storage: ExperimentsStorage,
        urlSession: URLSession,
        deviceIDs: DeviceIDSource,
        isDevBuild: Bool,
        readAttributes: @escaping @MainActor (String?) -> DeviceAttributes = { DeviceAttributes.read(appVersion: $0) },
        schedule: @escaping OutboxScheduler = defaultOutboxScheduler
    ) {
        self.storage = storage
        self.urlSession = urlSession
        self.deviceIDs = deviceIDs
        self.isDevBuild = isDevBuild
        self.readAttributes = readAttributes
        self.schedule = schedule
        self.remoteConfig = RemoteConfigStore(session: urlSession)
    }

    // MARK: Lifecycle

    /// Starts Detour Experiments. Call it once, as early in the launch as possible.
    public func start(config: DetourExperimentsConfig) {
        guard self.config == nil else {
            ExperimentsLogger.warn("start(config:) was called again and is ignored. Use setEnabled(_:) to change consent.")
            return
        }
        if isDevBuild {
            if config.apiKey.isEmpty { ExperimentsLogger.error("No API key: pass the apiKey of your Detour config.") }
            if config.appID.isEmpty { ExperimentsLogger.error("No App ID: pass the appID of your Detour config.") }
        }
        self.config = config
        registeredKeys = Set(config.registry.map(\.key))
        enabled = enabledBeforeStart ?? config.enabled
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleForeground() }
        }
        if enabled { activate() }
        updateReady()
    }

    /// Turns the SDK on or off, for example when the user gives or withdraws consent.
    ///
    /// While off, every experiment returns its control variant, every flag its default, and nothing
    /// is stored, fetched or sent. Turning it on starts the session of this launch. To also drop
    /// the data already stored, call `clearData()` after turning it off.
    ///
    /// Called before `start(config:)`, it is remembered and wins over `enabled` in the config.
    public func setEnabled(_ enabled: Bool) {
        guard config != nil else {
            enabledBeforeStart = enabled
            return
        }
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        enabled ? activate() : deactivate()
        updateReady()
        objectWillChange.send()
    }

    /// Waits until `isReady` is `true`.
    public func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    /// Reads forced variants from a link of the app, in debug builds only:
    /// `myapp://any?detour_experiments_force=<key>:<A-Z>`. The parameter may repeat.
    /// Returns whether the link forced any variant.
    @discardableResult
    public func handleURL(_ url: URL) -> Bool {
        guard isDevBuild else { return false }
        let forced = parseForcedVariants(url.absoluteString)
        guard !forced.isEmpty else { return false }
        forcedVariants.merge(forced) { _, new in new }
        objectWillChange.send()
        return true
    }

    // MARK: Reading

    public func experiment(_ declaration: DetourExperiment) -> DetourExperimentResult {
        warnIfUnregistered(declaration.key)
        let assignment = resolveAssignment(key: declaration.key, variants: declaration.variants, inputs: assignmentInputs)
        let result = DetourExperimentResult(
            variant: assignment.variant,
            payload: resolvePayload(
                declared: declaration.payloads[assignment.variant],
                remote: activeSession?.remoteConfig?.experiments[declaration.key]?.payloads?[assignment.variant]
            ),
            source: assignment.source,
            isResolved: isResolved,
            declaration: declaration,
            owner: self
        )
        if declaration.exposure == .auto { requestExposure(for: declaration) }
        return result
    }

    public func flag(_ declaration: DetourFlag) -> DetourFlagResult {
        warnIfUnregistered(declaration.key)
        let assignment = resolveFlag(
            key: declaration.key,
            variants: declaration.variants,
            defaultVariant: declaration.defaultVariant,
            inputs: assignmentInputs
        )
        let result = DetourFlagResult(
            isEnabled: assignment.variant != "A",
            variant: assignment.variant,
            payload: resolvePayload(
                declared: declaration.payloads[assignment.variant],
                remote: activeSession?.remoteConfig?.flags[declaration.key]?.payloads?[assignment.variant]
            ),
            source: assignment.source,
            isResolved: isResolved,
            declaration: declaration,
            owner: self
        )
        if declaration.exposure == .auto { requestExposure(for: declaration) }
        return result
    }

    // MARK: Events and data

    /// Sends the queued events now, unless a retry after a failure is still scheduled.
    public func flush() async {
        await sink?.flush()
    }

    /// Events queued and not yet sent.
    public var pendingEventCount: Int { sink?.pendingCount ?? 0 }

    /// Events dropped because the queue was full or they were older than seven days.
    public var droppedEventCount: Int { sink?.droppedCount ?? 0 }

    /// Fetches the remote config now. A new config takes effect from the next cold start.
    @discardableResult
    public func refreshRemoteConfig() async -> DetourRemoteConfigRefreshResult {
        guard let config, enabled else { return DetourRemoteConfigRefreshResult(changed: false, config: nil) }
        return await remoteConfig.refresh(apiKey: config.apiKey, appID: config.appID, cache: .noCache)
    }

    /// Drops the queued exposures and outcomes and the cached remote config, for withdrawn consent.
    /// Call `setEnabled(false)` first. The device ID stays: the Detour SDK owns it.
    ///
    /// Call it after `start(config:)`: the cached remote config is stored under the App ID. On a
    /// launch without consent, start with `enabled: false`, then clear.
    public func clearData() async {
        if config == nil {
            ExperimentsLogger.warn(
                "clearData() was called before start(config:), so the cached remote config stays. " +
                    "Call start(config:) with enabled: false first."
            )
        }
        // A refresh in flight would store its config after the clear. A request gives up after 8 s.
        await remoteConfig.whenRefreshSettles()
        liveOutboxes.clearAll()
        remoteConfig.clear()
        storage.removeValue(forKey: ExperimentsConstants.exposureOutboxKey)
        storage.removeValue(forKey: ExperimentsConstants.outcomeOutboxKey)
        storage.removeValue(forKey: ExperimentsConstants.remoteConfigKey(appID: config?.appID))
    }

    // MARK: Internals

    // A session taken before consent was withdrawn is not used: every assignment falls back.
    private var activeSession: ExperimentsSession? {
        enabled ? session : nil
    }

    // While disabled the defaults are final: an exposure is not held for a later session.
    var isResolved: Bool {
        guard config != nil else { return false }
        return enabled ? session != nil : true
    }

    private var assignmentInputs: AssignmentInputs {
        AssignmentInputs(
            deviceID: activeSession?.deviceID,
            overrides: isDevBuild ? (config?.overrides ?? [:]) : [:],
            forcedVariants: forcedVariants,
            remoteConfig: activeSession?.remoteConfig,
            attributes: activeSession?.attributes ?? DeviceAttributes()
        )
    }

    private func currentAssignment(for declaration: DetourDeclaration) -> ResolvedAssignment? {
        if let experiment = declaration as? DetourExperiment {
            return resolveAssignment(key: experiment.key, variants: experiment.variants, inputs: assignmentInputs)
        }
        if let flag = declaration as? DetourFlag {
            return resolveFlag(key: flag.key, variants: flag.variants, defaultVariant: flag.defaultVariant, inputs: assignmentInputs)
        }
        return nil
    }

    // An exposure requested before the assignment settles is held, then sent against the final one.
    func requestExposure(for declaration: DetourDeclaration) {
        guard isResolved else {
            pendingExposures[declaration.key] = declaration
            return
        }
        pendingExposures[declaration.key] = nil
        guard let assignment = currentAssignment(for: declaration), assignment.source.sendsExposure else { return }
        emit(.exposure(DetourExposureEvent(
            experimentKey: declaration.key,
            variant: assignment.variant,
            source: assignment.source,
            configVersion: activeSession?.remoteConfig?.version,
            timestamp: Date(),
            isDev: nil
        )))
    }

    // Resolved again, as for an exposure: a result read before the session started holds a default.
    func logOutcome(_ metric: String, value: Double?, step: Int?, for declaration: DetourExperiment) {
        let assignment = resolveAssignment(key: declaration.key, variants: declaration.variants, inputs: assignmentInputs)
        guard let event = buildOutcomeEvent(
            metric: metric,
            value: value,
            step: step,
            experimentKey: declaration.key,
            variant: assignment.variant,
            source: assignment.source,
            timestamp: Date()
        ) else { return }
        emit(.outcome(event))
    }

    // Exposures go out once per launch for each assignment. Outcomes always go out.
    private func emit(_ event: DetourExperimentEvent) {
        guard enabled, let config else { return }
        if case let .exposure(exposure) = event {
            let assignment = "\(exposure.experimentKey)\u{0}\(exposure.variant)\u{0}\(exposure.source.rawValue)"
            guard !sentExposures.contains(assignment) else { return }
            sentExposures.insert(assignment)
        }
        if let onLogEvent = config.onLogEvent {
            onLogEvent(event)
        } else {
            sink?.log(event)
        }
    }

    private func warnIfUnregistered(_ key: String) {
        guard isDevBuild, !registeredKeys.isEmpty, !registeredKeys.contains(key),
              !warnedUnregistered.contains(key)
        else { return }
        warnedUnregistered.insert(key)
        ExperimentsLogger.warn("\"\(key)\" is not in the registry passed to DetourExperimentsConfig. Add it there.")
    }

    private func activate() {
        guard let config else { return }
        remoteConfig.bind(appID: config.appID, storage: storage)
        // Not created while disabled: a new sink reads and writes its stored queue at once.
        if config.onLogEvent == nil {
            let sink = EventSink(
                apiKey: config.apiKey,
                appID: config.appID,
                devEvents: config.devEvents,
                isDevBuild: isDevBuild,
                storage: storage,
                session: urlSession,
                live: liveOutboxes,
                deviceID: { [deviceIDs] in deviceIDs.resolve() },
                attributes: { [weak self] in
                    self?.session?.attributes ?? self?.readAttributes(self?.config?.appVersion) ?? DeviceAttributes()
                },
                schedule: schedule
            )
            self.sink = sink
            Task { await sink.flush() }
        }
        startLaunch()
    }

    private func deactivate() {
        cancelLaunch()
        remoteConfig.pause()
        sink?.stop()
        sink = nil
    }

    private func handleForeground() {
        guard enabled, let config else { return }
        if let sink { Task { await sink.flush() } }
        Task { await remoteConfig.refresh(apiKey: config.apiKey, appID: config.appID, cache: .noCache) }
    }

    private func startLaunch() {
        guard launch == nil, session == nil, let config else { return }
        let firstLaunchTimeout = SessionTiming.clamp(config.firstLaunchTimeout)
        let refreshTimeout = SessionTiming.clamp(config.refreshTimeout)

        let state = LaunchState()
        state.firstLaunchBudgetElapsed = firstLaunchTimeout <= 0
        state.refreshBudgetElapsed = refreshTimeout <= 0
        launch = state

        state.subscription = remoteConfig.subscribe { [weak self] in self?.decideLaunch() }
        // Skips the HTTP cache when the launch waits for a fresh config.
        remoteConfig.prefetch(apiKey: config.apiKey, appID: config.appID, cache: refreshTimeout > 0 ? .noCache : .default)

        func after(_ seconds: TimeInterval, _ elapse: @escaping (LaunchState) -> Void) {
            state.timers.append(Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled, let self, self.launch === state else { return }
                elapse(state)
                self.decideLaunch()
            })
        }
        if !state.firstLaunchBudgetElapsed { after(firstLaunchTimeout) { $0.firstLaunchBudgetElapsed = true } }
        if !state.refreshBudgetElapsed { after(refreshTimeout) { $0.refreshBudgetElapsed = true } }

        decideLaunch()
    }

    private func decideLaunch() {
        guard let state = launch, let config else { return }
        // Both reads are synchronous here, so neither waits for the storage deadline.
        let ready = isSessionReady(SessionReadiness(
            deviceIDRead: true,
            configRead: remoteConfig.storageRead,
            hasConfig: remoteConfig.cached != nil,
            fetchSettled: remoteConfig.fetchSettled,
            firstLaunchBudgetElapsed: state.firstLaunchBudgetElapsed,
            refreshBudgetElapsed: state.refreshBudgetElapsed,
            storageDeadlineElapsed: false
        ))
        guard ready else { return }
        cancelLaunch()
        startSession(ExperimentsSession(
            deviceID: deviceIDs.resolve(),
            remoteConfig: remoteConfig.cached,
            attributes: readAttributes(config.appVersion)
        ))
    }

    // Consent withdrawn before the session started: no more waits for it.
    private func cancelLaunch() {
        guard let state = launch else { return }
        launch = nil
        state.timers.forEach { $0.cancel() }
        if let subscription = state.subscription { remoteConfig.unsubscribe(subscription) }
    }

    private func startSession(_ next: ExperimentsSession) {
        guard session == nil else { return }
        session = next
        updateReady()
        objectWillChange.send()
        let pending = Array(pendingExposures.values)
        pendingExposures = [:]
        pending.forEach(requestExposure(for:))
    }

    private func updateReady() {
        let ready = isResolved
        if isReady != ready { isReady = ready }
        guard ready else { return }
        let waiters = readyWaiters
        readyWaiters = []
        waiters.forEach { $0.resume() }
    }
}
