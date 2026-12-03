import UIKit
import XCTest
@testable import DetourExperiments

@MainActor
final class DetourExperimentsTests: XCTestCase {
    private let deviceID = "00000000-0000-4000-8000-000000000001"
    private let promo = DetourExperiment(key: "promo", variants: ["A", "B"], metrics: ["purchase"])
    private let darkMode = DetourFlag(key: "dark_mode")
    private var storage: InMemoryStorage!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        storage = InMemoryStorage()
    }

    private var created: [DetourExperiments] = []

    // Sends what each test queued before the next one starts recording requests.
    override func tearDown() async throws {
        for experiments in created { await experiments.flush() }
        created = []
        StubURLProtocol.reset()
        ExperimentsLogger.resetForTests()
        try await super.tearDown()
    }

    private func makeExperiments(isDevBuild: Bool = false) -> DetourExperiments {
        let experiments = DetourExperiments(
            storage: storage,
            urlSession: StubURLProtocol.session(),
            deviceIDs: DeviceIDSource(readDetourID: { [deviceID] in deviceID }),
            isDevBuild: isDevBuild,
            readAttributes: { _ in DeviceAttributes(platform: "ios", osVersion: "18.0", locale: "en-US", appVersion: "1.0") }
        )
        created.append(experiments)
        return experiments
    }

    private func config(enabled: Bool = true, firstLaunchTimeout: TimeInterval = 2, overrides: [String: String] = [:],
                        onLogEvent: ((DetourExperimentEvent) -> Void)? = nil) -> DetourExperimentsConfig {
        DetourExperimentsConfig(
            apiKey: "key",
            appID: "app",
            registry: [promo, darkMode],
            enabled: enabled,
            overrides: overrides,
            firstLaunchTimeout: firstLaunchTimeout,
            onLogEvent: onLogEvent
        )
    }

    // Every enrolled device lands in B.
    private func replyWithRules(version: Double = 3, delay: TimeInterval = 0) {
        StubURLProtocol.reply(to: ExperimentsConstants.remoteConfigURL, with: .init(
            body: remoteConfigJSON(
                version: version,
                experiments: ["promo": ruleJSON(weights: ["A": 0, "B": 1], payloads: ["B": .object(["title": .string("Remote")])])],
                flags: ["dark_mode": ruleJSON(weights: ["A": 0, "B": 1])]
            ),
            delay: delay
        ))
    }

    private var exposureEvents: [DetourJSON] {
        StubURLProtocol.requests(to: ExperimentsConstants.exposuresURL).flatMap { $0.body?["events"]?.arrayValue ?? [] }
    }

    private var appEvents: [DetourJSON] {
        StubURLProtocol.requests(to: ExperimentsConstants.appEventsURL).flatMap { $0.body?["events"]?.arrayValue ?? [] }
    }

    func testAssignsTheVariantsOfTheRemoteConfigOnceTheSessionStarts() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        let result = experiments.experiment(promo)
        XCTAssertEqual(result.variant, "B")
        XCTAssertEqual(result.source, .remote)
        XCTAssertTrue(result.isResolved)
        XCTAssertEqual(result.payload, ["title": .string("Remote")])

        let flag = experiments.flag(darkMode)
        XCTAssertTrue(flag.isEnabled)
        XCTAssertEqual(flag.variant, "B")
    }

    func testSendsAnExposureOncePerLaunchForEachAssignment() async throws {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        _ = experiments.experiment(promo)
        _ = experiments.experiment(promo)
        experiments.experiment(promo).logExposure()
        await experiments.flush()

        XCTAssertEqual(exposureEvents.count, 1)
        let event = try XCTUnwrap(exposureEvents.first)
        XCTAssertEqual(event["type"], .string("exposure"))
        XCTAssertEqual(event["experimentKey"], .string("promo"))
        XCTAssertEqual(event["variant"], .string("B"))
        XCTAssertEqual(event["source"], .string("remote"))
        XCTAssertEqual(event["configVersion"], .number(3))
        XCTAssertEqual(event["deviceId"], .string(deviceID))
        XCTAssertEqual(event["platform"], .string("ios"))
        XCTAssertEqual(event["appVersion"], .string("1.0"))
        XCTAssertNotNil(event["id"]?.stringValue)
        XCTAssertNil(event["isDev"])
        // The device ID is added at send time only.
        XCTAssertNil(storage.values[ExperimentsConstants.exposureOutboxKey].flatMap(DetourJSON.parse)?.arrayValue?.first?["deviceId"])
    }

    func testAManualExposureIsSentOnlyWhenLogged() async {
        replyWithRules()
        let manual = DetourExperiment(key: "promo", exposure: .manual)
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        let result = experiments.experiment(manual)
        await experiments.flush()
        XCTAssertTrue(exposureEvents.isEmpty)

        result.logExposure()
        await experiments.flush()
        XCTAssertEqual(exposureEvents.count, 1)
    }

    func testAnAssignmentWithNoRuleSendsNoExposure() async {
        StubURLProtocol.reply(to: ExperimentsConstants.remoteConfigURL, with: .init(body: remoteConfigJSON()))
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        let result = experiments.experiment(promo)
        await experiments.flush()

        XCTAssertEqual(result.variant, "A")
        XCTAssertEqual(result.source, .default)
        XCTAssertTrue(StubURLProtocol.requests(to: ExperimentsConstants.exposuresURL).isEmpty)
    }

    func testAnExposureReadBeforeTheSessionIsSentAgainstTheFinalVariant() async {
        replyWithRules(delay: 0.3)
        let experiments = makeExperiments()
        experiments.start(config: config())

        let early = experiments.experiment(promo)
        XCTAssertEqual(early.variant, "A")
        XCTAssertFalse(early.isResolved)
        XCTAssertFalse(experiments.isReady)

        await experiments.waitUntilReady()
        await experiments.flush()

        XCTAssertEqual(exposureEvents.map { $0["variant"] }, [.string("B")])
    }

    func testTheFirstLaunchStopsWaitingAfterItsBudget() async {
        replyWithRules(delay: 1)
        let experiments = makeExperiments()
        experiments.start(config: config(firstLaunchTimeout: 0.1))
        await experiments.waitUntilReady()

        // The config arrives later: it is cached for the next launch, and this one keeps its defaults.
        XCTAssertEqual(experiments.experiment(promo).source, .default)
        await waitFor { experiments.remoteConfig.cached != nil }
        XCTAssertEqual(experiments.experiment(promo).source, .default)
        XCTAssertNotNil(storage.values["detour-experiments:remote_config:app"])
    }

    func testLogsAnOutcomeAsAnAppEvent() async throws {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        experiments.experiment(promo).logOutcome("purchase", value: 9.99, step: 2)
        await experiments.flush()

        let event = try XCTUnwrap(appEvents.first)
        XCTAssertEqual(event["event_name"], .string("purchase"))
        XCTAssertEqual(event["platform"], .string("ios"))
        XCTAssertEqual(event["device_id"], .string(deviceID))
        XCTAssertNotNil(event["event_id"]?.stringValue)
        XCTAssertNotNil(event["timestamp"]?.stringValue)
        XCTAssertEqual(event["data"], .object([
            "experimentKey": .string("promo"),
            "variant": .string("B"),
            "value": .number(9.99),
            "step": .number(2),
        ]))
    }

    func testAnOutcomeOfAResultReadBeforeTheSessionIsLoggedAgainstTheFinalVariant() async throws {
        replyWithRules(delay: 0.3)
        let experiments = makeExperiments()
        experiments.start(config: config())

        let early = experiments.experiment(promo)
        XCTAssertEqual(early.variant, "A")
        XCTAssertFalse(early.isResolved)

        await experiments.waitUntilReady()
        early.logOutcome("purchase")
        await experiments.flush()

        let event = try XCTUnwrap(appEvents.first)
        XCTAssertEqual(event["data"]?["variant"], .string("B"))
    }

    func testDropsAnOutcomeWithAnInvalidMetricValueOrStep() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        let result = experiments.experiment(promo)
        result.logOutcome("Purchase Made")
        result.logOutcome("  ")
        result.logOutcome("purchase", value: .infinity)
        result.logOutcome("purchase", step: 51)
        await experiments.flush()

        XCTAssertTrue(StubURLProtocol.requests(to: ExperimentsConstants.appEventsURL).isEmpty)
    }

    func testDisabledReturnsTheDefaultsAndStoresFetchesAndSendsNothing() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config(enabled: false))

        XCTAssertTrue(experiments.isReady)
        let result = experiments.experiment(promo)
        XCTAssertEqual(result.variant, "A")
        XCTAssertEqual(result.source, .default)
        XCTAssertTrue(result.isResolved)
        result.logOutcome("purchase")
        XCTAssertEqual(experiments.flag(DetourFlag(key: "dark_mode", defaultVariant: "B")).variant, "B")

        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(StubURLProtocol.allRequests.isEmpty)
        XCTAssertTrue(storage.writes.isEmpty)
        XCTAssertTrue(storage.reads.isEmpty)
    }

    func testTurnedOffBeforeTheStartItStaysOff() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.setEnabled(false)
        experiments.start(config: config())

        XCTAssertTrue(experiments.isReady)
        XCTAssertEqual(experiments.experiment(promo).source, .default)

        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(StubURLProtocol.allRequests.isEmpty)
        XCTAssertTrue(storage.writes.isEmpty)
        XCTAssertTrue(storage.reads.isEmpty)
    }

    func testTurnedOnBeforeTheStartItStartsTheSession() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.setEnabled(true)
        experiments.start(config: config(enabled: false))

        XCTAssertFalse(experiments.isReady)
        await experiments.waitUntilReady()
        XCTAssertEqual(experiments.experiment(promo).variant, "B")
    }

    func testOffAgainStopsFetchingAndOnAgainUsesTheSessionOfThisLaunch() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()
        XCTAssertEqual(experiments.experiment(promo).variant, "B")
        await experiments.flush()

        experiments.setEnabled(false)
        let requestsWhileOn = StubURLProtocol.allRequests.count
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        let refresh = await experiments.refreshRemoteConfig()
        try? await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertFalse(refresh.changed)
        XCTAssertEqual(StubURLProtocol.allRequests.count, requestsWhileOn)
        XCTAssertEqual(experiments.experiment(promo).source, .default)

        experiments.setEnabled(true)
        XCTAssertTrue(experiments.isReady)
        XCTAssertEqual(experiments.experiment(promo).variant, "B")
    }

    func testALaterOptInStartsTheSession() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config(enabled: false))
        XCTAssertTrue(experiments.isReady)

        experiments.setEnabled(true)
        XCTAssertFalse(experiments.isReady)
        await experiments.waitUntilReady()

        XCTAssertEqual(experiments.experiment(promo).variant, "B")
    }

    func testWithdrawnConsentIgnoresTheSessionAndStopsSending() async {
        replyWithRules()
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        experiments.setEnabled(false)
        let result = experiments.experiment(promo)
        result.logOutcome("purchase")
        await experiments.flush()

        XCTAssertEqual(result.variant, "A")
        XCTAssertEqual(result.source, .default)
        XCTAssertTrue(StubURLProtocol.requests(to: ExperimentsConstants.exposuresURL).isEmpty)
        XCTAssertTrue(StubURLProtocol.requests(to: ExperimentsConstants.appEventsURL).isEmpty)
    }

    func testAFetchInFlightStoresNothingOnceTurnedOff() async {
        replyWithRules(delay: 0.3)
        let experiments = makeExperiments()
        experiments.start(config: config())
        experiments.setEnabled(false)

        await experiments.remoteConfig.whenRefreshSettles()

        XCTAssertNil(experiments.remoteConfig.cached)
        XCTAssertNil(storage.values[storedConfigKey])

        // The dropped request does not count as the fetch of this launch, so an opt-in fetches again.
        experiments.setEnabled(true)
        await experiments.waitUntilReady()
        XCTAssertEqual(experiments.experiment(promo).variant, "B")
        XCTAssertEqual(StubURLProtocol.requests(to: ExperimentsConstants.remoteConfigURL).count, 2)
    }

    func testClearDataWaitsForAFetchInFlightAndDropsTheStoredData() async {
        replyWithRules(delay: 0.3)
        storage.set(DetourJSON.array([]).encodedString(), forKey: ExperimentsConstants.outcomeOutboxKey)
        let experiments = makeExperiments()
        experiments.start(config: config(firstLaunchTimeout: 0))
        experiments.setEnabled(false)

        await experiments.clearData()

        XCTAssertNil(experiments.remoteConfig.cached)
        XCTAssertNil(storage.values["detour-experiments:remote_config:app"])
        XCTAssertNil(storage.values[ExperimentsConstants.exposureOutboxKey])
        XCTAssertNil(storage.values[ExperimentsConstants.outcomeOutboxKey])
    }

    private let storedConfigKey = "detour-experiments:remote_config:app"

    private func storeDataOfAnEarlierLaunch() {
        storage.set(remoteConfigJSON(version: 2), forKey: storedConfigKey)
        storage.set(DetourJSON.array([]).encodedString(), forKey: ExperimentsConstants.exposureOutboxKey)
        storage.set(DetourJSON.array([]).encodedString(), forKey: ExperimentsConstants.outcomeOutboxKey)
    }

    private func assertNoStoredData(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(storage.values[storedConfigKey], file: file, line: line)
        XCTAssertNil(storage.values[ExperimentsConstants.exposureOutboxKey], file: file, line: line)
        XCTAssertNil(storage.values[ExperimentsConstants.outcomeOutboxKey], file: file, line: line)
    }

    func testClearDataAfterAFetchThatFailsDropsTheStoredData() async {
        StubURLProtocol.reply(
            to: ExperimentsConstants.remoteConfigURL,
            with: .init(delay: 0.3, failure: .notConnectedToInternet)
        )
        storeDataOfAnEarlierLaunch()
        let experiments = makeExperiments()
        experiments.start(config: config(firstLaunchTimeout: 0))
        experiments.setEnabled(false)

        await experiments.clearData()

        XCTAssertNil(experiments.remoteConfig.cached)
        assertNoStoredData()
    }

    func testClearDataWithNoFetchInFlightDropsTheStoredData() async {
        storeDataOfAnEarlierLaunch()
        let experiments = makeExperiments()
        experiments.start(config: config(enabled: false))

        await experiments.clearData()

        assertNoStoredData()
        XCTAssertTrue(StubURLProtocol.allRequests.isEmpty)
    }

    func testClearDataKeepsTheDeviceIDAndTheSession() async {
        replyWithRules()
        storage.set(deviceID, forKey: "Detour_deviceId")
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()
        await experiments.flush()

        experiments.setEnabled(false)
        await experiments.clearData()

        XCTAssertEqual(storage.values["Detour_deviceId"], deviceID)
        XCTAssertEqual(experiments.session?.deviceID, deviceID)
        experiments.setEnabled(true)
        XCTAssertTrue(experiments.isReady)
    }

    func testDropsAnOutcomeWithAReservedNameBeforeItIsQueued() async {
        replyWithRules()
        let manualPromo = DetourExperiment(key: "promo", exposure: .manual)
        let experiments = makeExperiments()
        experiments.start(config: config())
        await experiments.waitUntilReady()

        let result = experiments.experiment(manualPromo)
        for metric in ["af_purchase", "dt_purchase", "opened_via_universal_link", "Purchase"] {
            result.logOutcome(metric)
            XCTAssertEqual(experiments.pendingEventCount, 0, metric)
        }
        await experiments.flush()
        XCTAssertTrue(StubURLProtocol.requests(to: ExperimentsConstants.appEventsURL).isEmpty)

        result.logOutcome("purchase")
        await experiments.flush()
        XCTAssertEqual(appEvents.map { $0["event_name"] }, [.string("purchase")])
    }

    func testCustomOnLogEventGetsEachExposureOnce() async {
        replyWithRules()
        var events: [DetourExperimentEvent] = []
        let experiments = makeExperiments()
        experiments.start(config: config(onLogEvent: { events.append($0) }))
        await experiments.waitUntilReady()

        _ = experiments.experiment(promo)
        _ = experiments.experiment(promo)

        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(StubURLProtocol.requests(to: ExperimentsConstants.exposuresURL).isEmpty)
    }

    func testOverridesAndForcedVariantsApplyOnlyInDebugBuilds() async {
        replyWithRules()
        let release = makeExperiments(isDevBuild: false)
        release.start(config: config(overrides: ["promo": "A"]))
        await release.waitUntilReady()
        XCTAssertFalse(release.handleURL(URL(string: "myapp://home?detour_experiments_force=promo:A")!))
        XCTAssertEqual(release.experiment(promo).source, .remote)

        let debug = makeExperiments(isDevBuild: true)
        debug.start(config: config(overrides: ["dark_mode": "A"]))
        await debug.waitUntilReady()
        XCTAssertTrue(debug.handleURL(URL(string: "myapp://home?detour_experiments_force=promo:A")!))
        XCTAssertEqual(debug.experiment(promo).variant, "A")
        XCTAssertEqual(debug.experiment(promo).source, .devOverride)
        XCTAssertEqual(debug.flag(darkMode).variant, "A")
        await debug.flush()
        let forced = exposureEvents.filter { $0["source"] == .string("devOverride") }
        XCTAssertEqual(forced.map { $0["isDev"] }, [.bool(true), .bool(true)])
        XCTAssertFalse(exposureEvents.contains { $0["source"] == .string("remote") && $0["isDev"] != nil })
    }
}
