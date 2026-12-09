import Foundation

private func isVersionAttribute(_ attribute: String) -> Bool {
    attribute == "appVersion" || attribute == "osVersion"
}

private func versionParts(_ version: String) -> [Double]? {
    let parts = version.components(separatedBy: ".")
    var numbers: [Double] = []
    for part in parts {
        guard !part.isEmpty, part.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let number = Double(part)
        else { return nil }
        numbers.append(number)
    }
    return numbers
}

/// -1, 0 or 1, or `nil` when either side is not a version made of numbers.
func compareVersions(_ a: String, _ b: String) -> Int? {
    guard let x = versionParts(a), let y = versionParts(b) else { return nil }
    for i in 0..<max(x.count, y.count) {
        let difference = (i < x.count ? x[i] : 0) - (i < y.count ? y[i] : 0)
        if difference != 0 { return difference < 0 ? -1 : 1 }
    }
    return 0
}

private func languageOf(_ locale: String) -> String {
    (locale.components(separatedBy: CharacterSet(charactersIn: "-_")).first ?? "").lowercased()
}

private func deviceValue(_ attribute: String, _ attributes: DeviceAttributes) -> String? {
    let value: String?
    switch attribute {
    case "platform": value = attributes.platform
    case "appVersion": value = attributes.appVersion
    case "osVersion": value = attributes.osVersion
    case "locale": value = attributes.locale
    case "channel": value = attributes.channel
    case "runtimeVersion": value = attributes.runtimeVersion
    case "bundle":
        guard let isEmbedded = attributes.isEmbedded else { return nil }
        return isEmbedded ? "embedded" : "update"
    default: return nil
    }
    guard let value, !value.isEmpty else { return nil }
    return value
}

private func sameValue(_ attribute: String, _ device: String, _ value: String) -> Bool {
    if attribute == "locale" { return languageOf(device) == languageOf(value) }
    if isVersionAttribute(attribute) { return compareVersions(device, value) == 0 }
    return device == value
}

private struct AudienceCondition {
    let attribute: String
    let `operator`: String
    let values: [String]

    init?(_ json: DetourJSON) {
        guard case let .string(attribute)? = json["attribute"],
              case let .string(op)? = json["operator"],
              case let .array(rawValues)? = json["values"]
        else { return nil }
        let values = rawValues.compactMap(\.stringValue)
        guard values.count == rawValues.count else { return nil }
        self.attribute = attribute
        self.operator = op
        self.values = values
    }
}

// A device with no value for the attribute, or a non-numeric version, fails `is_not` too.
private func matchesCondition(_ condition: AudienceCondition, _ attributes: DeviceAttributes) -> Bool {
    let attribute = condition.attribute
    let values = condition.values
    guard let device = deviceValue(attribute, attributes), !values.isEmpty else { return false }
    if isVersionAttribute(attribute), versionParts(device) == nil { return false }

    switch condition.operator {
    case "is":
        return values.contains { sameValue(attribute, device, $0) }
    case "is_not":
        return !values.contains { sameValue(attribute, device, $0) }
    case "at_least", "below":
        guard isVersionAttribute(attribute), values.count == 1,
              let order = compareVersions(device, values[0])
        else { return false }
        return condition.operator == "at_least" ? order >= 0 : order < 0
    default:
        return false
    }
}

// Both this SDK and the dashboard test `Fixtures/audience-vectors.json`: change the rules together.
func matchesAudience(_ audience: DetourJSON?, _ attributes: DeviceAttributes) -> Bool {
    guard let audience, audience != .null else { return true }
    guard case let .array(conditions) = audience else { return false }
    return conditions.allSatisfy { json in
        guard let condition = AudienceCondition(json) else { return false }
        return matchesCondition(condition, attributes)
    }
}
