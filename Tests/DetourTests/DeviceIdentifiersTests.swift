import XCTest
@testable import Detour

@MainActor
final class DeviceIdentifiersTests: XCTestCase {
    private final class Provider: DetourAttributionProvider, @unchecked Sendable {
        func didStart(_ host: DetourAttributionHost) {}
        func didLogConversion(_ conversion: DetourConversion) {}
        func attributionToken() async -> String? { nil }
        func advertisingID() -> String? { "6d92078a-8246-4ba4-ae5b-76104861e7dc" }
        var isIDFVAvailable = true
        func vendorID() throws -> String? {
            guard isIDFVAvailable else { throw CancellationError() }
            return "0f3c2b1a-1111-4222-8333-944455556666"
        }
    }

    private let idfa = AdvertisingID.idfa("6d92078a-8246-4ba4-ae5b-76104861e7dc")

    override func tearDown() async throws {
        AttributionMode.register(nil)
    }

    private let flagOn = SdkConfig(schemaVersion: 1, consentGateDefaults: [:], featureFlags: ["read_advertising_id": true])
    private let flagOff = SdkConfig(schemaVersion: 1, consentGateDefaults: [:])

    func testTheAdvertisingIDNeedsConsentToSharingWithAdNetworksAndTheServerFlag() {
        AttributionMode.register(Provider())

        XCTAssertEqual(AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .send, config: flagOn).advertisingID, idfa)
        XCTAssertEqual(AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .drop, config: flagOn), .none)
        XCTAssertEqual(AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .send, config: flagOff), .none)
    }

    func testAnAnswerNotKnownYetKeepsTheAdvertisingIDOnTheServer() {
        AttributionMode.register(Provider())

        let waiting = AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .wait, config: flagOn)
        XCTAssertNil(waiting.advertisingID)
        XCTAssertEqual(waiting.unknownFields, ["advertising_id"])

        let noConfig = AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .send, config: nil)
        XCTAssertEqual(noConfig, DeviceIdentifiers(unknownFields: ["advertising_id", "idfv"]))
    }

    func testCoreSendsNoIdentifiers() {
        AttributionMode.register(Provider())

        XCTAssertEqual(AttributionMode.deviceIdentifiers(for: .core, adNetworkSharing: .send, config: flagOn), .none)
    }

    func testTheIDFVNeedsTheServerFlagButNotSharingWithAdNetworks() {
        AttributionMode.register(Provider())

        let idfvOn = SdkConfig(schemaVersion: 1, consentGateDefaults: [:], featureFlags: ["read_idfv": true])
        XCTAssertEqual(
            AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .drop, config: idfvOn).idfv,
            "0f3c2b1a-1111-4222-8333-944455556666"
        )
        XCTAssertNil(AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .send, config: flagOn).idfv)
    }

    func testAnIDFVIOSDoesNotHaveYetStaysOnTheServer() {
        let provider = Provider()
        provider.isIDFVAvailable = false
        AttributionMode.register(provider)

        let idfvOn = SdkConfig(schemaVersion: 1, consentGateDefaults: [:], featureFlags: ["read_idfv": true])
        let identifiers = AttributionMode.deviceIdentifiers(for: .mmp, adNetworkSharing: .drop, config: idfvOn)
        XCTAssertNil(identifiers.idfv)
        XCTAssertEqual(identifiers.unknownFields, ["idfv"])
    }

    func testTheIDFVGoesAsAString() throws {
        let fields = DeviceIdentifiersReporter.changes(
            current: DeviceIdentifiers(idfv: "0f3c2b1a-1111-4222-8333-944455556666").encodedFields,
            unknown: [],
            sentHashes: [:]
        ).fields
        XCTAssertEqual(fields["idfv"] as? String, "0f3c2b1a-1111-4222-8333-944455556666")
    }

    func testOnlyChangedFieldsGoOutAndAGoneValueIsCleared() throws {
        let first = DeviceIdentifiersReporter.changes(current: DeviceIdentifiers(advertisingID: idfa).encodedFields, unknown: [], sentHashes: [:])
        let sentField = try XCTUnwrap(first.fields["advertising_id"] as? [String: String])
        XCTAssertEqual(sentField, ["id": idfa.id, "type": "idfa"])

        let unchanged = DeviceIdentifiersReporter.changes(current: DeviceIdentifiers(advertisingID: idfa).encodedFields, unknown: [], sentHashes: first.hashes)
        XCTAssertTrue(unchanged.fields.isEmpty)

        let withdrawn = DeviceIdentifiersReporter.changes(current: [:], unknown: [], sentHashes: first.hashes)
        XCTAssertTrue(withdrawn.fields["advertising_id"] is NSNull)
        XCTAssertTrue(withdrawn.hashes.isEmpty)

        let notKnown = DeviceIdentifiersReporter.changes(current: [:], unknown: ["advertising_id"], sentHashes: first.hashes)
        XCTAssertTrue(notKnown.fields.isEmpty)
        XCTAssertEqual(notKnown.hashes, first.hashes)
    }

    func testAnAnsweredStateIsNotSentAgainButAFailedOneIs() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DeviceIdentifiersTests"))
        defaults.removePersistentDomain(forName: "DeviceIdentifiersTests")
        var bodies: [[String: Any]] = []
        var answer = false
        let reporter = DeviceIdentifiersReporter(
            defaults: defaults,
            canSend: { true },
            current: { DeviceIdentifiers(advertisingID: self.idfa) },
            deviceID: { "3f2b8c1e-9d4a-4c55-8f0e-2a6b7c8d9e01" },
            send: { body in
                bodies.append(body)
                return answer
            },
            isActive: { false }
        )

        reporter.sync()
        await Task.yield()
        reporter.sync()
        await Task.yield()
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies.first?["device_id"] as? String, "3f2b8c1e-9d4a-4c55-8f0e-2a6b7c8d9e01")

        answer = true
        reporter.sync()
        await Task.yield()
        reporter.sync()
        await Task.yield()
        XCTAssertEqual(bodies.count, 3)
    }

    func testAFailedSendIsTriedAgainWhileTheAppIsOnTheScreenAndStopsOnceAnswered() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DeviceIdentifiersRetryTests"))
        defaults.removePersistentDomain(forName: "DeviceIdentifiersRetryTests")
        var answers = [false, true]
        var sendCount = 0
        let reporter = DeviceIdentifiersReporter(
            defaults: defaults,
            canSend: { true },
            current: { DeviceIdentifiers(advertisingID: self.idfa) },
            deviceID: { "device" },
            send: { _ in
                sendCount += 1
                return answers.isEmpty ? true : answers.removeFirst()
            },
            isActive: { true },
            retryDelays: [10_000_000, 10_000_000, 10_000_000]
        )

        reporter.sync()
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(sendCount, 2)
    }

    func testNoRetryOffTheScreenOrAfterTheAppLeftIt() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DeviceIdentifiersNoRetryTests"))
        defaults.removePersistentDomain(forName: "DeviceIdentifiersNoRetryTests")
        var isActive = false
        var sendCount = 0
        let reporter = DeviceIdentifiersReporter(
            defaults: defaults,
            canSend: { true },
            current: { DeviceIdentifiers(advertisingID: self.idfa) },
            deviceID: { "device" },
            send: { _ in
                sendCount += 1
                return false
            },
            isActive: { isActive },
            retryDelays: [50_000_000]
        )

        reporter.sync()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(sendCount, 1)

        isActive = true
        reporter.startVisit()
        await Task.yield()
        reporter.stopRetries()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(sendCount, 2)
    }

    func testWhatTheFirstMatchCarriedIsNotSentAgain() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DeviceIdentifiersMatchTests"))
        defaults.removePersistentDomain(forName: "DeviceIdentifiersMatchTests")
        var current = DeviceIdentifiers(advertisingID: idfa)
        var bodies: [[String: Any]] = []
        let reporter = DeviceIdentifiersReporter(
            defaults: defaults,
            canSend: { true },
            current: { current },
            deviceID: { "device" },
            send: { body in
                bodies.append(body)
                return true
            },
            isActive: { false }
        )

        reporter.markSent(current, deviceID: "device")
        reporter.sync()
        await Task.yield()
        XCTAssertTrue(bodies.isEmpty)

        current = .none
        reporter.sync()
        await Task.yield()
        XCTAssertTrue(bodies.first?["advertising_id"] is NSNull)
    }

    func testIdentifiersGoOnlyAfterTheFirstMatchAndAsMmp() {
        XCTAssertTrue(DeviceIdentifiersReporter.canSend(isStarted: true, isMatchInFlight: false, isFirstLaunch: false, sdkPackage: .mmp))
        XCTAssertFalse(DeviceIdentifiersReporter.canSend(isStarted: false, isMatchInFlight: false, isFirstLaunch: false, sdkPackage: .mmp))
        XCTAssertFalse(DeviceIdentifiersReporter.canSend(isStarted: true, isMatchInFlight: true, isFirstLaunch: false, sdkPackage: .mmp))
        XCTAssertFalse(DeviceIdentifiersReporter.canSend(isStarted: true, isMatchInFlight: false, isFirstLaunch: true, sdkPackage: .mmp))
        XCTAssertFalse(DeviceIdentifiersReporter.canSend(isStarted: true, isMatchInFlight: false, isFirstLaunch: false, sdkPackage: .core))
    }

    func testTheMatchRequestCarriesTheAdvertisingID() throws {
        var request = SignalMatchRequest(
            platform: "ios", model: "iPhone15,2", manufacturer: "Apple", systemVersion: "18.6",
            screenWidth: 393, screenHeight: 852, scale: 3, locale: [LocaleTag(languageTag: "pl-PL")],
            timezone: "Europe/Warsaw", userAgent: "ua", timestamp: 0, pastedLink: nil,
            deviceID: "3f2b8c1e-9d4a-4c55-8f0e-2a6b7c8d9e01", userID: nil
        )
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertNil(json["advertising_id"])

        request.advertisingID = idfa
        json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["advertising_id"] as? [String: String], ["id": idfa.id, "type": "idfa"])
    }
}
