import Foundation
import Combine
import Detour
import DetourExperiments

@MainActor
final class DetourDemoState: ObservableObject {
    static let shared = DetourDemoState()

    @Published var isResolvingInitialLink: Bool = true
    @Published var lastRoute: String = "No route yet"
    @Published var lastLinkType: String = "-"
    @Published var eventLog: [String] = []

    private init() {}

    func recordLinkResult(_ result: DetourResult, source: String) {
        if let route = result.route {
            lastRoute = route
        }

        if let linkType = result.linkType {
            lastLinkType = linkType.rawValue
        }

        let linkValue = result.link?.url ?? "nil"
        appendLog("[\(source)] route=\(result.route ?? "nil"), linkType=\(result.linkType?.rawValue ?? "nil"), link=\(linkValue)")
    }

    func appendLog(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        eventLog.insert("\(timestamp) \(message)", at: 0)

        if eventLog.count > 20 {
            eventLog = Array(eventLog.prefix(20))
        }
    }

    func markInitialLinkResolved() {
        isResolvingInitialLink = false
    }
}

// The experiments and flags this example reads. Create them in the Detour dashboard with the same keys.
enum DemoExperiments {
    static let paywallCopy = DetourExperiment(
        key: "paywall_copy",
        variants: ["A", "B"],
        metrics: ["purchase"],
        payloads: [
            "A": ["title": .string("Go Premium")],
            "B": ["title": .string("Unlock everything")],
        ]
    )
    static let newCheckout = DetourFlag(key: "new_checkout")

    static func config(apiKey: String, appID: String) -> DetourExperimentsConfig {
        DetourExperimentsConfig(apiKey: apiKey, appID: appID, registry: [paywallCopy, newCheckout])
    }
}
