import Foundation

struct RemoteRule: Equatable {
    let enabled: Bool
    let rolloutPercent: Double
    let variants: [String]
    let variantWeights: [String: Double]?
    let winner: String?
    let payloads: [String: DetourJSON]?
    // Not validated here. `matchesAudience` rejects an audience it cannot read, so one bad
    // audience does not drop the other rules. `nil` when the rule has none.
    let audience: DetourJSON?

    init(
        enabled: Bool,
        rolloutPercent: Double,
        variants: [String],
        variantWeights: [String: Double]? = nil,
        winner: String? = nil,
        payloads: [String: DetourJSON]? = nil,
        audience: DetourJSON? = nil
    ) {
        self.enabled = enabled
        self.rolloutPercent = rolloutPercent
        self.variants = variants
        self.variantWeights = variantWeights
        self.winner = winner
        self.payloads = payloads
        self.audience = audience
    }

    init?(json: DetourJSON) {
        guard case let .object(rule) = json,
              case let .bool(enabled)? = rule["enabled"],
              case let .number(rolloutPercent)? = rule["rolloutPercent"],
              rolloutPercent.isFinite,
              case let .array(rawVariants)? = rule["variants"],
              !rawVariants.isEmpty
        else { return nil }

        let variants = rawVariants.compactMap(\.stringValue)
        guard variants.count == rawVariants.count else { return nil }

        var weights: [String: Double]?
        switch rule["variantWeights"] {
        case nil:
            weights = nil
        case let .object(rawWeights)?:
            weights = rawWeights.compactMapValues(\.numberValue)
        default:
            return nil
        }

        let winner: String?
        switch rule["winner"] {
        case .null?:
            winner = nil
        case let .string(value)?:
            winner = value
        default:
            return nil
        }

        self.init(
            enabled: enabled,
            rolloutPercent: rolloutPercent,
            variants: variants,
            variantWeights: weights,
            winner: winner,
            payloads: rule["payloads"]?.objectValue,
            audience: rule["audience"]
        )
    }
}

/// The remote config of the App, as the Detour dashboard publishes it.
public struct DetourRemoteConfig: Equatable, Sendable {
    public let version: Double
    public let updatedAt: String?
    let experiments: [String: RemoteRule]
    let flags: [String: RemoteRule]
    // The payload as received, with only the rules that could be read. Stored as the cache.
    let raw: DetourJSON

    static func parse(_ json: DetourJSON) -> DetourRemoteConfig? {
        guard case var .object(object) = json,
              case let .number(version)? = object["version"],
              let experiments = readRules(object["experiments"]),
              let flags = readRules(object["flags"])
        else { return nil }

        object["experiments"] = .object(experiments.raw)
        object["flags"] = .object(flags.raw)
        return DetourRemoteConfig(
            version: version,
            updatedAt: object["updatedAt"]?.stringValue,
            experiments: experiments.rules,
            flags: flags.rules,
            raw: .object(object)
        )
    }

    static func parse(_ string: String?) -> DetourRemoteConfig? {
        guard let string, !string.isEmpty, let json = DetourJSON.parse(string) else { return nil }
        return parse(json)
    }

    // A rule that cannot be read is left out, so one bad rule does not block every other rule.
    // Its experiment or flag then stays on control, as if it had no rule.
    private static func readRules(_ value: DetourJSON?) -> (rules: [String: RemoteRule], raw: [String: DetourJSON])? {
        guard case let .object(object)? = value else { return nil }
        var rules: [String: RemoteRule] = [:]
        var raw: [String: DetourJSON] = [:]
        for (key, json) in object {
            guard let rule = RemoteRule(json: json) else { continue }
            rules[key] = rule
            raw[key] = json
        }
        return (rules, raw)
    }
}
