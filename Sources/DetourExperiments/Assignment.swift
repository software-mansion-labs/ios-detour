import Foundation

struct ResolvedAssignment: Equatable {
    let variant: String
    let source: DetourAssignmentSource
}

enum RuleKind {
    case experiment
    case flag
}

func controlVariant(_ variants: [String]?) -> String {
    guard let variants, let first = variants.first, !variants.contains("A") else { return "A" }
    return first
}

// A rule without weights splits evenly: an experiment over every variant, a flag over all but A.
// Keep in sync with the dashboard's `splitWeights`.
func ruleWeights(variants: [String], variantWeights: [String: Double]?, kind: RuleKind) -> [String: Double] {
    if let weights = variantWeights, variants.contains(where: { (weights[$0] ?? 0) > 0 }) {
        return weights
    }
    var even: [String: Double] = [:]
    for variant in variants {
        even[variant] = kind == .flag && variant == "A" ? 0 : 1
    }
    return even
}

func bucketVariant(_ bucket: Int, variants: [String], variantWeights: [String: Double]?, kind: RuleKind) -> String {
    bucketToMultiVariant(
        bucket,
        variants: variants,
        weights: ruleWeights(variants: variants, variantWeights: variantWeights, kind: kind)
    )
}

// Enrollment uses its own hash, so raising the rollout does not change anyone's variant.
func isEnrolled(deviceID: String, key: String, rolloutPercent: Double) -> Bool {
    Double(enrollmentBucket(deviceID: deviceID, key: key)) < rolloutPercent
}

// The winner comes before the audience: every device gets it.
func applyRemoteRule(
    deviceID: String?,
    key: String,
    rule: RemoteRule,
    kind: RuleKind,
    held: String,
    undecided: String,
    attributes: DeviceAttributes
) -> ResolvedAssignment {
    if let winner = rule.winner, !winner.isEmpty {
        return ResolvedAssignment(variant: winner, source: .remoteWinner)
    }
    if !rule.enabled {
        return ResolvedAssignment(variant: held, source: .paused)
    }
    if !matchesAudience(rule.audience, attributes) {
        return ResolvedAssignment(variant: held, source: .untargeted)
    }
    guard let deviceID else {
        return ResolvedAssignment(variant: undecided, source: .default)
    }
    if !isEnrolled(deviceID: deviceID, key: key, rolloutPercent: rule.rolloutPercent) {
        return ResolvedAssignment(variant: held, source: .notEnrolled)
    }
    let variant = bucketVariant(
        bucket(deviceID: deviceID, key: key),
        variants: rule.variants,
        variantWeights: rule.variantWeights,
        kind: kind
    )
    return ResolvedAssignment(variant: variant, source: .remote)
}

// A variant added on the dashboard after the build shipped is held on control and logs no exposure.
func holdUndeclared(
    key: String,
    assignment: ResolvedAssignment,
    variants: [String]?,
    control: String
) -> ResolvedAssignment {
    guard let variants, !variants.contains(assignment.variant) else { return assignment }
    ExperimentsLogger.warnOnceInDev(
        "undeclared-variant:\(key)",
        "\"\(key)\" resolved to variant \"\(assignment.variant)\", which this build does not declare " +
            "(\(variants.joined(separator: ", "))). It stays on \(control) and logs no exposure."
    )
    return ResolvedAssignment(variant: control, source: .undeclared)
}

struct AssignmentInputs {
    var deviceID: String?
    var overrides: [String: String] = [:]
    var forcedVariants: [String: String] = [:]
    var remoteConfig: DetourRemoteConfig?
    var attributes = DeviceAttributes()
}

// A forced variant comes from an untrusted link, so one the experiment never declared is ignored.
func resolveAssignment(key: String, variants: [String]?, inputs: AssignmentInputs) -> ResolvedAssignment {
    let control = controlVariant(variants)
    return holdUndeclared(
        key: key,
        assignment: decideAssignment(key: key, variants: variants, inputs: inputs),
        variants: variants,
        control: control
    )
}

private func decideAssignment(key: String, variants: [String]?, inputs: AssignmentInputs) -> ResolvedAssignment {
    if let forced = inputs.forcedVariants[key], !forced.isEmpty, variants?.contains(forced) ?? true {
        return ResolvedAssignment(variant: forced, source: .devOverride)
    }

    if let override = inputs.overrides[key], !override.isEmpty {
        return ResolvedAssignment(variant: override, source: .devOverride)
    }

    if let rule = inputs.remoteConfig?.experiments[key] {
        let control = controlVariant(variants ?? rule.variants)
        return applyRemoteRule(
            deviceID: inputs.deviceID,
            key: key,
            rule: rule,
            kind: .experiment,
            held: control,
            undecided: control,
            attributes: inputs.attributes
        )
    }

    return ResolvedAssignment(variant: controlVariant(variants), source: .default)
}

func resolveFlag(
    key: String,
    variants: [String] = ["A", "B"],
    defaultVariant: String = "A",
    inputs: AssignmentInputs
) -> ResolvedAssignment {
    if let forced = inputs.forcedVariants[key], variants.contains(forced) {
        return ResolvedAssignment(variant: forced, source: .devOverride)
    }

    if let override = inputs.overrides[key], variants.contains(override) {
        return ResolvedAssignment(variant: override, source: .devOverride)
    }

    if let rule = inputs.remoteConfig?.flags[key] {
        let assignment = applyRemoteRule(
            deviceID: inputs.deviceID,
            key: key,
            rule: rule,
            kind: .flag,
            held: "A",
            undecided: defaultVariant,
            attributes: inputs.attributes
        )
        return holdUndeclared(key: key, assignment: assignment, variants: variants, control: "A")
    }

    return ResolvedAssignment(variant: defaultVariant, source: .default)
}
