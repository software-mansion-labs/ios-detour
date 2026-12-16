import Foundation

private let forceParameter = "detour_experiments_force"

// The only validation between an untrusted link and the forced variants. Never remove it.
private func isVariantLetter(_ value: String) -> Bool {
    value.count == 1 && value.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) }
}

// Reads `detour_experiments_force=<key>:<A-Z>`, which may repeat, from a link of the app.
func parseForcedVariants(_ url: String) -> [String: String] {
    var forced: [String: String] = [:]
    let parts = url.components(separatedBy: "?")
    guard parts.count > 1, !parts[1].isEmpty else { return forced }

    for pair in parts[1].components(separatedBy: "&") {
        let nameAndValue = pair.components(separatedBy: "=")
        guard nameAndValue.count >= 2 else { continue }
        // `removingPercentEncoding` is nil for a malformed escape such as "%E0%A4%A".
        guard nameAndValue[0].removingPercentEncoding == forceParameter else { continue }

        let keyAndVariant = (nameAndValue[1].removingPercentEncoding ?? "").components(separatedBy: ":")
        let key = keyAndVariant[0]
        guard !key.isEmpty, keyAndVariant.count >= 2 else { continue }
        let variant = keyAndVariant[1]
        if isVariantLetter(variant) { forced[key] = variant }
    }
    return forced
}
