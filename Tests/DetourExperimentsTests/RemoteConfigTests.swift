import XCTest
@testable import DetourExperiments

@MainActor
final class RemoteConfigTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.reset()
        super.tearDown()
    }

    func testKeepsAWellFormedPayloadAsItIs() throws {
        let config = try XCTUnwrap(DetourRemoteConfig.parse(remoteConfigJSON(
            version: 3,
            experiments: ["promo": ruleJSON(variants: ["A", "B", "C"], weights: ["A": 1, "B": 2, "C": 0])],
            flags: ["dark_mode": ruleJSON(rolloutPercent: 50)]
        )))
        XCTAssertEqual(config.version, 3)
        XCTAssertEqual(config.experiments["promo"]?.variants, ["A", "B", "C"])
        XCTAssertEqual(config.experiments["promo"]?.variantWeights, ["A": 1, "B": 2, "C": 0])
        XCTAssertEqual(config.flags["dark_mode"]?.rolloutPercent, 50)
    }

    func testLeavesOutARuleItCannotReadAndKeepsTheOthers() throws {
        let numberAsEnabled = DetourJSON.object([
            "enabled": .number(1), "rolloutPercent": .number(100), "variants": .array([.string("A")]), "winner": .null,
        ])
        let noWinner = DetourJSON.object([
            "enabled": .bool(true), "rolloutPercent": .number(100), "variants": .array([.string("A")]),
        ])
        let noVariants = DetourJSON.object([
            "enabled": .bool(true), "rolloutPercent": .number(100), "variants": .array([]), "winner": .null,
        ])
        let config = try XCTUnwrap(DetourRemoteConfig.parse(remoteConfigJSON(
            experiments: ["good": ruleJSON(), "number": numberAsEnabled, "noWinner": noWinner, "noVariants": noVariants]
        )))
        XCTAssertEqual(Set(config.experiments.keys), ["good"])
        XCTAssertEqual(config.raw["experiments"]?.objectValue?.keys.sorted(), ["good"])
    }

    func testRejectsAPayloadWithNoVersionOrNoRuleMaps() {
        XCTAssertNil(DetourRemoteConfig.parse(#"{"experiments":{},"flags":{}}"#))
        XCTAssertNil(DetourRemoteConfig.parse(#"{"version":1,"experiments":{}}"#))
        XCTAssertNil(DetourRemoteConfig.parse(#"{"version":1,"experiments":[],"flags":{}}"#))
        XCTAssertNil(DetourRemoteConfig.parse("not json"))
    }

    func testOnlyANewerVersionReplacesTheCachedConfig() throws {
        let storage = InMemoryStorage()
        let store = RemoteConfigStore(session: StubURLProtocol.session())
        store.bind(appID: "app", storage: storage)
        XCTAssertTrue(store.apply(DetourRemoteConfig.parse(remoteConfigJSON(version: 2))))
        XCTAssertFalse(store.apply(DetourRemoteConfig.parse(remoteConfigJSON(version: 2))))
        XCTAssertFalse(store.apply(DetourRemoteConfig.parse(remoteConfigJSON(version: 1))))
        XCTAssertEqual(store.cached?.version, 2)
        XCTAssertNotNil(storage.values["detour-experiments:remote_config:app"])
    }

    func testReadsTheCachedConfigOfTheAppBack() {
        let storage = InMemoryStorage(["detour-experiments:remote_config:app": remoteConfigJSON(version: 7)])
        let store = RemoteConfigStore(session: StubURLProtocol.session())
        store.bind(appID: "app", storage: storage)
        XCTAssertEqual(store.cached?.version, 7)
        XCTAssertTrue(store.storageRead)
    }

    func testAnAccessLostAnswerDropsTheCachedConfig() async {
        for status in [401, 403, 404] {
            StubURLProtocol.reset()
            StubURLProtocol.reply(to: ExperimentsConstants.remoteConfigURL, with: .init(status: status))
            let storage = InMemoryStorage(["detour-experiments:remote_config:app": remoteConfigJSON(version: 7)])
            let store = RemoteConfigStore(session: StubURLProtocol.session())
            store.bind(appID: "app", storage: storage)

            let result = await store.refresh(apiKey: "key", appID: "app", cache: .noCache)

            XCTAssertTrue(result.changed, "\(status)")
            XCTAssertNil(store.cached, "\(status)")
            XCTAssertNil(storage.values["detour-experiments:remote_config:app"], "\(status)")
            XCTAssertTrue(store.fetchSettled)
        }
    }

    func testA500KeepsTheCachedConfig() async {
        StubURLProtocol.reply(to: ExperimentsConstants.remoteConfigURL, with: .init(status: 500))
        let storage = InMemoryStorage(["detour-experiments:remote_config:app": remoteConfigJSON(version: 7)])
        let store = RemoteConfigStore(session: StubURLProtocol.session())
        store.bind(appID: "app", storage: storage)

        let result = await store.refresh(apiKey: "key", appID: "app", cache: .noCache)

        XCTAssertFalse(result.changed)
        XCTAssertEqual(store.cached?.version, 7)
    }

    func testSendsTheHeadersOfTheSDK() async throws {
        StubURLProtocol.reply(to: ExperimentsConstants.remoteConfigURL, with: .init(body: remoteConfigJSON(version: 4)))
        let store = RemoteConfigStore(session: StubURLProtocol.session())
        store.bind(appID: "app", storage: InMemoryStorage())

        let result = await store.refresh(apiKey: "key", appID: "app", cache: .noCache)

        XCTAssertEqual(result.config?.version, 4)
        let request = try XCTUnwrap(StubURLProtocol.requests(to: ExperimentsConstants.remoteConfigURL).first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.headers["Authorization"], "Bearer key")
        XCTAssertEqual(request.headers["X-App-ID"], "app")
        XCTAssertEqual(request.headers["X-SDK"], "detour-experiments-ios/\(ExperimentsConstants.sdkVersion)")
    }

    func testConcurrentRefreshesShareOneRequest() async {
        StubURLProtocol.reply(to: ExperimentsConstants.remoteConfigURL, with: .init(body: remoteConfigJSON(version: 4), delay: 0.2))
        let store = RemoteConfigStore(session: StubURLProtocol.session())
        store.bind(appID: "app", storage: InMemoryStorage())

        async let first = store.refresh(apiKey: "key", appID: "app", cache: .noCache)
        async let second = store.refresh(apiKey: "key", appID: "app", cache: .noCache)
        _ = await (first, second)

        XCTAssertEqual(StubURLProtocol.requests(to: ExperimentsConstants.remoteConfigURL).count, 1)
    }
}
