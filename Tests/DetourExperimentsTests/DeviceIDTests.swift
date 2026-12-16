import Detour
import XCTest
@testable import DetourExperiments

@MainActor
final class DeviceIDTests: XCTestCase {
    func testUsesTheDeviceIDOfTheDetourSDK() {
        XCTAssertEqual(DeviceIDSource().resolve(), Detour.deviceID())
    }

    func testLowercasesTheIDDetourReturns() {
        let source = DeviceIDSource(readDetourID: { "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE" })
        XCTAssertEqual(source.resolve(), "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    }

    func testAnInvalidIDFromDetourGivesOneIDInMemory() {
        var reads = 0
        let source = DeviceIDSource(readDetourID: {
            reads += 1
            return "not-a-guid"
        })
        let id = source.resolve()
        XCTAssertTrue(DeviceIDSource.isGUID(id))
        XCTAssertEqual(source.resolve(), id)
        XCTAssertEqual(reads, 1)
    }

    func testNeverWritesTheDeviceIDKeyOfDetour() async {
        StubURLProtocol.reset()
        let storage = InMemoryStorage()
        let experiments = DetourExperiments(
            storage: storage,
            urlSession: StubURLProtocol.session(),
            deviceIDs: DeviceIDSource(readDetourID: { "00000000-0000-4000-8000-000000000001" }),
            isDevBuild: false
        )
        experiments.start(config: DetourExperimentsConfig(apiKey: "key", appID: "app", firstLaunchTimeout: 0))
        await experiments.waitUntilReady()
        experiments.experiment(DetourExperiment(key: "promo")).logOutcome("purchase")
        await experiments.flush()

        XCTAssertFalse(storage.writes.contains("Detour_deviceId"))
        XCTAssertNil(storage.values["Detour_deviceId"])
        StubURLProtocol.reset()
    }
}
