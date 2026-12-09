import XCTest
@testable import DetourExperiments

final class EventNamesTests: XCTestCase {
    func testAcceptsAValidName() {
        for name in ["purchase", "level_complete", "a", "step_2", "app_open", String(repeating: "x", count: 64)] {
            XCTAssertNil(EventNames.problem(name), name)
        }
    }

    func testRefusesANameOutsideThePattern() {
        let names = ["", "Level", "level-complete", "level complete", "zażółć", String(repeating: "x", count: 65)]
        for name in names {
            XCTAssertEqual(EventNames.problem(name), "event names must match ^[a-z0-9_]{1,64}$", name)
        }
    }

    func testRefusesTheReservedPrefixes() {
        for name in ["af_install", "dt_click", "af_"] {
            XCTAssertEqual(EventNames.problem(name), "the af_ and dt_ prefixes are reserved", name)
        }
    }

    func testRefusesTheReservedName() {
        XCTAssertEqual(EventNames.problem("opened_via_universal_link"), "this name is reserved for Detour")
    }
}
