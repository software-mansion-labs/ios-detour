import SwiftUI
import Detour
import DetourExperiments

@main
struct DetourSwiftUIExampleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        DetourExperiments.shared.start(config: DemoExperiments.config(
            apiKey: DetourConfig.example.apiKey,
            appID: DetourConfig.example.appID
        ))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(title: "Detour SwiftUI Example")
                // SwiftUI passes custom scheme links and Universal Links here, including the link that opened the app.
                // It does not pass Universal Links to .onContinueUserActivity.
                .onOpenURL { url in
                    // Debug builds only: ?detour_experiments_force=<key>:<A-Z> forces a variant.
                    DetourExperiments.shared.handleURL(url)
                    Task {
                        let result = await Detour.shared.processLink(url, config: .example)
                        DetourDemoState.shared.recordLinkResult(result, source: "open_url")
                    }
                }
        }
    }
}
