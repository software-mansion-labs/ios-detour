// CONTRACT: Wrappers that bridge this SDK (such as the Flutter plugin)
// ship a marker class so requests carry the wrapper's own X-SDK value instead of
// "ios/<version>". The class must be visible to the Objective-C runtime as exactly
// "DetourWrapperMarker" and respond to the class selector "sdkHeaderValue" with an
// NSString, e.g. "flutter/1.2.0".
//
// "DetourFlutterMarker" is still checked, so Flutter plugin releases that predate
// the generic marker keep reporting as Flutter.
// Counterpart: detour-flutter-plugin/ios/Classes/DetourFlutterMarker.swift

import Foundation

enum DetourConstants {
    static let sdkType = "ios"
    static let wrapperMarkerClassNames = ["DetourWrapperMarker", "DetourFlutterMarker"]
    static let wrapperSdkHeaderSelector = NSSelectorFromString("sdkHeaderValue")
    // Keep the native SDK version explicit because static linking can place Detour types
    // in the host app bundle, making bundle-based version lookup return the app version.
    static let sdkVersion = "1.1.2"
    static let sdkHeaderField = "X-SDK"
    static let sdkPackageHeaderField = "X-SDK-Package"
    static let sdkHeaderValue: String = resolveSdkHeader(
        markerClassNames: wrapperMarkerClassNames,
        fallback: "\(sdkType)/\(sdkVersion)"
    )

    /// Returns the value of the first marker class that exists and returns a non-empty
    /// string, or `fallback` when none does (pure native apps). Wrappers expose the final
    /// header value directly to avoid static-lib bundle issues.
    static func resolveSdkHeader(markerClassNames: [String], fallback: String) -> String {
        for className in markerClassNames {
            guard let markerClass = NSClassFromString(className) as? NSObject.Type,
                  markerClass.responds(to: wrapperSdkHeaderSelector),
                  let value = markerClass.perform(wrapperSdkHeaderSelector)?.takeUnretainedValue() as? String,
                  !value.isEmpty
            else { continue }
            return value
        }
        return fallback
    }

    static let apiUrl: URL? = URL(string: "https://godetour.dev/api/link/match-link")
    static let resolveShortUrl: URL? = URL(string: "https://godetour.dev/api/link/resolve-short")
    static let analyticsEventUrl: URL? = URL(string: "https://godetour.dev/api/analytics/event")
    static let analyticsRetentionUrl: URL? = URL(string: "https://godetour.dev/api/analytics/retention")
    static let universalLinkClickUrl: URL? = URL(string: "https://godetour.dev/api/link/universal-link-click")
}
