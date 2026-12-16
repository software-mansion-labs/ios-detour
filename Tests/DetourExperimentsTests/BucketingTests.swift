import XCTest
@testable import DetourExperiments

final class BucketingTests: XCTestCase {
    private let deviceIDs = (0..<400).map { index in
        "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - String(index).count) + String(index)
    }

    func testMatchesTheReferenceValuesOfMurmurHash3() {
        XCTAssertEqual(MurmurHash3.hash("", seed: 0), 0)
        XCTAssertEqual(MurmurHash3.hash("", seed: 1), 0x514e_28b7)
        XCTAssertEqual(MurmurHash3.hash("hello", seed: 0), 0x248b_fa47)
        XCTAssertEqual(MurmurHash3.hash("The quick brown fox jumps over the lazy dog", seed: 0), 0x2e4f_f723)
    }

    // Computed with the React Native SDK, so both SDKs put one device in the same group.
    func testGivesTheBucketsOfTheReactNativeSDK() {
        let expected: [(String, Int, Int)] = [
            ("00000000-0000-4000-8000-000000000000", 60, 42),
            ("00000000-0000-4000-8000-000000000001", 5, 91),
            ("00000000-0000-4000-8000-000000000002", 21, 82),
            ("00000000-0000-4000-8000-000000000003", 31, 72),
            ("00000000-0000-4000-8000-000000000042", 81, 81),
            ("00000000-0000-4000-8000-000000000399", 31, 81),
            ("aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", 72, 82),
        ]
        for (deviceID, expectedBucket, expectedEnrollment) in expected {
            XCTAssertEqual(bucket(deviceID: deviceID, key: "promo"), expectedBucket, deviceID)
            XCTAssertEqual(enrollmentBucket(deviceID: deviceID, key: "promo"), expectedEnrollment, deviceID)
        }
    }

    // JavaScript hashes the low byte of each UTF-16 code unit, not UTF-8 bytes.
    func testHashesTheLowByteOfEachUTF16CodeUnit() {
        XCTAssertEqual(MurmurHash3.hash("\u{0141}"), MurmurHash3.hash("A"))
    }

    func testKeepsEveryBucketInZeroToNinetyNineAndReachesMostOfThem() {
        var seen = Set<Int>()
        for deviceID in deviceIDs {
            let value = bucket(deviceID: deviceID, key: "promo")
            XCTAssertTrue((0..<100).contains(value))
            seen.insert(value)
        }
        XCTAssertGreaterThan(seen.count, 90)
    }

    // The dashboard tests the same file against its own copy of the split.
    func testSplitsTheBucketsAsTheDashboardDoes() throws {
        for vector in try Fixtures.json("bucket-vectors").arrayValue ?? [] {
            let name = vector["name"]?.stringValue ?? "?"
            let kind: RuleKind = vector["kind"]?.stringValue == "flag" ? .flag : .experiment
            let variants = vector["variants"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let weights = vector["variantWeights"]?.objectValue?.compactMapValues(\.numberValue)
            let arms = (0..<100).map { bucketVariant($0, variants: variants, variantWeights: weights, kind: kind) }
            XCTAssertEqual(arms.joined(), vector["arms"]?.stringValue, name)
        }
    }

    func testEnrollsTheBucketsTheDashboardCounts() throws {
        for vector in try Fixtures.json("bucket-vectors").arrayValue ?? [] {
            let name = vector["name"]?.stringValue ?? "?"
            let enrolled = Array(try XCTUnwrap(vector["enrolled"]?.stringValue))
            let rollout = try XCTUnwrap(vector["rolloutPercent"]?.numberValue)
            XCTAssertEqual(enrolled.count, 100, name)
            for deviceID in deviceIDs {
                let enrollment = enrollmentBucket(deviceID: deviceID, key: "promo")
                XCTAssertEqual(
                    isEnrolled(deviceID: deviceID, key: "promo", rolloutPercent: rollout),
                    enrolled[enrollment] == "1",
                    "\(name) \(deviceID)"
                )
            }
        }
    }

    func testRaisingTheRolloutKeepsEveryEnrolledDeviceEnrolled() {
        for deviceID in deviceIDs where isEnrolled(deviceID: deviceID, key: "promo", rolloutPercent: 10) {
            XCTAssertTrue(isEnrolled(deviceID: deviceID, key: "promo", rolloutPercent: 50))
        }
    }
}
