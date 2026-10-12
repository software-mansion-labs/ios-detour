import XCTest
@testable import Detour

@objc(DetourTestFirstMarker)
final class DetourTestFirstMarker: NSObject {
    @objc static let sdkHeaderValue = "wrapper/9.9.9"
}

@objc(DetourTestSecondMarker)
final class DetourTestSecondMarker: NSObject {
    @objc static let sdkHeaderValue = "flutter/9.9.9"
}

@objc(DetourTestBlankMarker)
final class DetourTestBlankMarker: NSObject {
    @objc static let sdkHeaderValue = ""
}

@objc(DetourTestNoSelectorMarker)
final class DetourTestNoSelectorMarker: NSObject {}

final class SdkHeaderResolverTests: XCTestCase {
    private let fallback = "ios/test"

    func testFallsBackWhenNoMarkerExists() {
        XCTAssertEqual(DetourConstants.resolveSdkHeader(markerClassNames: ["DetourMissingMarker"], fallback: fallback), fallback)
    }

    func testFirstExistingMarkerWins() {
        let names = ["DetourTestFirstMarker", "DetourTestSecondMarker"]
        XCTAssertEqual(DetourConstants.resolveSdkHeader(markerClassNames: names, fallback: fallback), "wrapper/9.9.9")
    }

    func testMissingMarkerIsSkipped() {
        let names = ["DetourMissingMarker", "DetourTestSecondMarker"]
        XCTAssertEqual(DetourConstants.resolveSdkHeader(markerClassNames: names, fallback: fallback), "flutter/9.9.9")
    }

    func testBlankValueAndMissingSelectorAreIgnored() {
        let names = ["DetourTestBlankMarker", "DetourTestNoSelectorMarker"]
        XCTAssertEqual(DetourConstants.resolveSdkHeader(markerClassNames: names, fallback: fallback), fallback)
    }

    func testGenericMarkerIsCheckedBeforeFlutterMarker() {
        XCTAssertEqual(DetourConstants.wrapperMarkerClassNames, ["DetourWrapperMarker", "DetourFlutterMarker"])
    }

    func testNativeAppsReportTheIosHeader() {
        XCTAssertEqual(DetourConstants.sdkHeaderValue, "ios/\(DetourConstants.sdkVersion)")
    }
}
