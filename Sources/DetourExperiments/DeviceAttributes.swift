import Foundation
import UIKit

/// What audience rules match against, and what exposures carry.
struct DeviceAttributes: Equatable {
    var platform: String?
    var osVersion: String?
    var locale: String?
    var appVersion: String?
    // Set by the React Native SDK from Expo Updates. A native app has none, so a rule on them never matches.
    var channel: String?
    var runtimeVersion: String?
    var updateId: String?
    var isEmbedded: Bool?

    // The dashboard refuses an exposure whose version or locale is longer.
    static let maxLength = 64

    @MainActor
    static func read(appVersion: String?) -> DeviceAttributes {
        var attributes = DeviceAttributes()
        attributes.platform = "ios"
        attributes.osVersion = sendable(UIDevice.current.systemVersion)
        attributes.locale = sendable(currentLocaleTag())
        attributes.appVersion = sendable(appVersion)
            ?? sendable(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        return attributes
    }

    var json: [String: DetourJSON] {
        var json: [String: DetourJSON] = [:]
        if let platform { json["platform"] = .string(platform) }
        if let osVersion { json["osVersion"] = .string(osVersion) }
        if let locale { json["locale"] = .string(locale) }
        if let appVersion { json["appVersion"] = .string(appVersion) }
        if let channel { json["channel"] = .string(channel) }
        if let runtimeVersion { json["runtimeVersion"] = .string(runtimeVersion) }
        if let updateId { json["updateId"] = .string(updateId) }
        if let isEmbedded { json["isEmbedded"] = .bool(isEmbedded) }
        return json
    }

    private static func sendable(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf16.count <= maxLength else { return nil }
        return value
    }

    // A BCP 47 tag such as "en-US", as the React Native SDK reads it.
    private static func currentLocaleTag() -> String {
        if #available(iOS 16, *) {
            return Locale.current.identifier(.bcp47)
        }
        let identifier = Locale.current.identifier
        let withoutKeywords = identifier.split(separator: "@", maxSplits: 1).first.map(String.init) ?? identifier
        return withoutKeywords.replacingOccurrences(of: "_", with: "-")
    }
}
