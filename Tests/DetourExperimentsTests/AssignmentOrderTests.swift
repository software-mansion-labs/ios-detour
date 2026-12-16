import XCTest
@testable import DetourExperiments

// A case turns on its own rule and every rule after it, so it passes only while its own rule is
// checked first: swapping two rules of the order fails a case.
final class AssignmentOrderTests: XCTestCase {
    private let key = "promo"
    private let deviceID = "00000000-0000-4000-8000-000000000001"
    private let declared = ["A", "B", "C", "D"]
    // The flag's default is B, so "no device id" (the default) differs from a held flag (A).
    private let flagDefault = "B"

    private struct Rules {
        var forced: String?
        var override: String?
        var winner: String?
        var paused = false
        var outsideAudience = false
        var noDeviceID = false
        var notEnrolled = false
        // Every enrolled device lands here, so the case does not depend on the hash.
        var bucket: String?
    }

    private static let order = ["override", "winner", "paused", "outsideAudience", "noDeviceID", "notEnrolled", "bucket"]

    private func from(_ first: String) -> Rules {
        let later = Set(Self.order.drop(while: { $0 != first }))
        var rules = Rules()
        if later.contains("override") { rules.override = "C" }
        if later.contains("winner") { rules.winner = "D" }
        if later.contains("paused") { rules.paused = true }
        if later.contains("outsideAudience") { rules.outsideAudience = true }
        if later.contains("noDeviceID") { rules.noDeviceID = true }
        if later.contains("notEnrolled") { rules.notEnrolled = true }
        if later.contains("bucket") { rules.bucket = "C" }
        return rules
    }

    private struct Case {
        let name: String
        let rules: Rules
        let experiment: ResolvedAssignment
        let flag: ResolvedAssignment
    }

    private func r(_ variant: String, _ source: DetourAssignmentSource) -> ResolvedAssignment {
        ResolvedAssignment(variant: variant, source: source)
    }

    private var cases: [Case] {
        var forced = from("override")
        forced.forced = "B"
        var forcedUndeclared = from("override")
        forcedUndeclared.forced = "E"
        var winnerUndeclared = from("winner")
        winnerUndeclared.winner = "E"
        return [
            Case(name: "forced variant", rules: forced, experiment: r("B", .devOverride), flag: r("B", .devOverride)),
            Case(name: "a forced variant the build does not declare is skipped", rules: forcedUndeclared,
                 experiment: r("C", .devOverride), flag: r("C", .devOverride)),
            Case(name: "override", rules: from("override"), experiment: r("C", .devOverride), flag: r("C", .devOverride)),
            Case(name: "winner", rules: from("winner"), experiment: r("D", .remoteWinner), flag: r("D", .remoteWinner)),
            Case(name: "paused", rules: from("paused"), experiment: r("A", .paused), flag: r("A", .paused)),
            Case(name: "outside the audience", rules: from("outsideAudience"), experiment: r("A", .untargeted), flag: r("A", .untargeted)),
            Case(name: "no device id", rules: from("noDeviceID"), experiment: r("A", .default), flag: r(flagDefault, .default)),
            Case(name: "outside the rollout", rules: from("notEnrolled"), experiment: r("A", .notEnrolled), flag: r("A", .notEnrolled)),
            Case(name: "bucket", rules: from("bucket"), experiment: r("C", .remote), flag: r("C", .remote)),
            Case(name: "a bucket the build does not declare is held", rules: Rules(bucket: "E"),
                 experiment: r("A", .undeclared), flag: r("A", .undeclared)),
            Case(name: "a winner the build does not declare is held", rules: winnerUndeclared,
                 experiment: r("A", .undeclared), flag: r("A", .undeclared)),
        ]
    }

    private func remoteRule(_ rules: Rules) -> DetourJSON {
        let variants = declared + ["E"]
        var rule = ruleJSON(
            enabled: !rules.paused,
            rolloutPercent: rules.notEnrolled ? 0 : 100,
            variants: variants,
            weights: Dictionary(uniqueKeysWithValues: variants.map { ($0, $0 == rules.bucket ? 1 : 0) }),
            winner: rules.winner
        )
        if rules.outsideAudience, case var .object(object) = rule {
            object["audience"] = .array([.object([
                "attribute": .string("platform"),
                "operator": .string("is"),
                "values": .array([.string("android")]),
            ])])
            rule = .object(object)
        }
        return rule
    }

    private func inputs(_ rules: Rules, flag: Bool) -> AssignmentInputs {
        let rule = remoteRule(rules)
        let config = DetourRemoteConfig.parse(remoteConfigJSON(
            experiments: flag ? [:] : [key: rule],
            flags: flag ? [key: rule] : [:]
        ))
        XCTAssertNotNil(config)
        return AssignmentInputs(
            deviceID: rules.noDeviceID ? nil : deviceID,
            overrides: rules.override.map { [key: $0] } ?? [:],
            forcedVariants: rules.forced.map { [key: $0] } ?? [:],
            remoteConfig: config,
            attributes: DeviceAttributes(platform: "ios")
        )
    }

    override func tearDown() {
        ExperimentsLogger.resetForTests()
        super.tearDown()
    }

    func testResolveAssignmentFollowsTheOrderOfTheRules() {
        for testCase in cases {
            XCTAssertEqual(
                resolveAssignment(key: key, variants: declared, inputs: inputs(testCase.rules, flag: false)),
                testCase.experiment,
                testCase.name
            )
        }
    }

    func testAnExperimentOverrideTheBuildDoesNotDeclareIsHeld() {
        var rules = from("override")
        rules.override = "E"
        XCTAssertEqual(resolveAssignment(key: key, variants: declared, inputs: inputs(rules, flag: false)), r("A", .undeclared))
    }

    func testAnExperimentWithNoRemoteRuleGetsControl() {
        XCTAssertEqual(
            resolveAssignment(key: key, variants: declared, inputs: AssignmentInputs(deviceID: deviceID)),
            r("A", .default)
        )
    }

    func testResolveFlagFollowsTheOrderOfTheRules() {
        for testCase in cases {
            XCTAssertEqual(
                resolveFlag(key: key, variants: declared, defaultVariant: flagDefault, inputs: inputs(testCase.rules, flag: true)),
                testCase.flag,
                testCase.name
            )
        }
    }

    func testAFlagOverrideTheBuildDoesNotDeclareIsSkipped() {
        var rules = from("override")
        rules.override = "E"
        XCTAssertEqual(
            resolveFlag(key: key, variants: declared, defaultVariant: flagDefault, inputs: inputs(rules, flag: true)),
            r("D", .remoteWinner)
        )
    }

    func testAFlagWithNoRemoteRuleGetsItsDefault() {
        XCTAssertEqual(
            resolveFlag(key: key, variants: declared, defaultVariant: flagDefault, inputs: AssignmentInputs(deviceID: deviceID)),
            r(flagDefault, .default)
        )
    }

    func testOnlyRemoteAndOverrideSourcesSendAnExposure() {
        let sending = Set(DetourAssignmentSource.allCases.filter(\.sendsExposure))
        XCTAssertEqual(sending, [.remote, .devOverride])
    }
}

extension DetourAssignmentSource: CaseIterable {
    public static var allCases: [DetourAssignmentSource] {
        [.devOverride, .remote, .paused, .untargeted, .notEnrolled, .remoteWinner, .undeclared, .default]
    }
}
