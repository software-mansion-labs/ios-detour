import XCTest
@testable import Detour
@testable import DetourExperiments

final class VersionTests: XCTestCase {
    // A release bumps both constants by hand.
    func testHasTheVersionOfDetour() {
        XCTAssertEqual(ExperimentsConstants.sdkVersion, DetourConstants.sdkVersion)
    }
}
