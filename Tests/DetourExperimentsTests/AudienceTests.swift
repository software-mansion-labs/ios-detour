import XCTest
@testable import DetourExperiments

final class AudienceTests: XCTestCase {
    private func attributes(_ json: DetourJSON?) -> DeviceAttributes {
        DeviceAttributes(
            platform: json?["platform"]?.stringValue,
            osVersion: json?["osVersion"]?.stringValue,
            locale: json?["locale"]?.stringValue,
            appVersion: json?["appVersion"]?.stringValue,
            channel: json?["channel"]?.stringValue,
            runtimeVersion: json?["runtimeVersion"]?.stringValue,
            updateId: json?["updateId"]?.stringValue,
            isEmbedded: json?["isEmbedded"]?.boolValue
        )
    }

    // The dashboard tests the same file against its own `matchesAudience`.
    func testMatchesTheSharedVectors() throws {
        let vectors = try XCTUnwrap(try Fixtures.json("audience-vectors").arrayValue)
        XCTAssertFalse(vectors.isEmpty)
        for vector in vectors {
            XCTAssertEqual(
                matchesAudience(vector["audience"], attributes(vector["attributes"])),
                vector["matches"]?.boolValue,
                vector["name"]?.stringValue ?? "?"
            )
        }
    }

    func testAnAudienceThatIsNotAListMatchesNoDevice() {
        let ios = DeviceAttributes(platform: "ios")
        XCTAssertFalse(matchesAudience(.object(["attribute": .string("platform")]), ios))
        XCTAssertFalse(matchesAudience(.string("everyone"), ios))
    }

    func testAConditionWithAnUnknownShapeMatchesNoDevice() {
        let condition = DetourJSON.object(["attribute": .string("platform"), "is": .string("ios")])
        XCTAssertFalse(matchesAudience(.array([condition]), DeviceAttributes(platform: "ios")))
    }

    func testComparesVersions() {
        XCTAssertEqual(compareVersions("2.3", "2.3.0"), 0)
        XCTAssertEqual(compareVersions("2", "2.0.1"), -1)
        XCTAssertEqual(compareVersions("2.10", "2.9"), 1)
        XCTAssertNil(compareVersions("2.3-beta", "2.3"))
    }
}
