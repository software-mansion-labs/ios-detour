import XCTest
@testable import DetourExperiments

final class CaptureLinkTests: XCTestCase {
    func testReadsEveryForcedVariantOfTheLink() {
        XCTAssertEqual(
            parseForcedVariants("myapp://home?detour_experiments_force=promo%3AB&detour_experiments_force=darkMode:A"),
            ["promo": "B", "darkMode": "A"]
        )
    }

    func testIgnoresAValueThatIsNotOneCapitalLetter() {
        XCTAssertEqual(parseForcedVariants("myapp://home?detour_experiments_force=promo:b"), [:])
        XCTAssertEqual(parseForcedVariants("myapp://home?detour_experiments_force=promo:AB"), [:])
        XCTAssertEqual(parseForcedVariants("myapp://home?detour_experiments_force=promo"), [:])
    }

    func testALinkWithAMalformedEscapeDoesNotThrow() {
        XCTAssertEqual(parseForcedVariants("myapp://home?foo=%E0%A4%A&bar=1"), [:])
        XCTAssertEqual(parseForcedVariants("myapp://home?%E0%A4%A=1"), [:])
        XCTAssertEqual(
            parseForcedVariants("myapp://home?detour_experiments_force=%E0%A4%A&detour_experiments_force=promo:B"),
            ["promo": "B"]
        )
    }
}
