import SwiftUI
import Detour
import DetourExperiments

// The SwiftUI example uses this file too.
struct ContentView: View {
    let title: String
    @ObservedObject private var demoState = DetourDemoState.shared
    @ObservedObject private var experiments = DetourExperiments.shared

    init(title: String) {
        self.title = title
    }

    var body: some View {
        Group {
            if demoState.isResolvingInitialLink {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Resolving Detour link...")
                        .font(.headline)
                    Text("Please wait")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(title)
                            .font(.title)
                            .bold()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Last route: \(demoState.lastRoute)")
                            Text("Last link type: \(demoState.lastLinkType)")
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        Text("Links scenarios")
                            .font(.headline)

                        Text("Open the app from a custom scheme, universal link, or deferred deep link to see entries in the log.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Divider()

                        Text("Analytics scenarios")
                            .font(.headline)

                        Button("Log typed event: add_to_cart") {
                            DetourAnalytics.logEvent(.addToCart, data: ["sku": "example-sku", "price": 129.0])
                            demoState.appendLog("[analytics] add_to_cart logged")
                        }

                        Button("Log custom event") {
                            DetourAnalytics.logEvent("promo_banner_tap", data: ["placement": "home_top"])
                            demoState.appendLog("[analytics] promo_banner_tap logged")
                        }

                        Button("Log retention event") {
                            DetourAnalytics.logRetention("day_7_return")
                            demoState.appendLog("[analytics] day_7_return retention logged")
                        }

                        Divider()

                        experimentsSection

                        Divider()

                        Text("Recent log")
                            .font(.headline)

                        ForEach(demoState.eventLog, id: \.self) { line in
                            Text(line)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
            }
        }
    }
}

extension ContentView {
    // Reading a result logs its exposure once the variants of this launch are known.
    @ViewBuilder
    private var experimentsSection: some View {
        let paywall = experiments.experiment(DemoExperiments.paywallCopy)
        let checkout = experiments.flag(DemoExperiments.newCheckout)

        Text("Experiments scenarios")
            .font(.headline)

        VStack(alignment: .leading, spacing: 6) {
            Text("Ready: \(experiments.isReady ? "yes" : "no")")
            Text("paywall_copy: \(paywall.variant) (\(paywall.source.rawValue))")
            Text("Title: \(paywall.payload?["title"]?.stringValue ?? "-")")
            Text("new_checkout: \(checkout.isEnabled ? "on" : "off") (\(checkout.source.rawValue))")
        }
        .foregroundStyle(.secondary)

        Button("Log outcome: purchase") {
            paywall.logOutcome("purchase", value: 9.99)
            demoState.appendLog("[experiments] purchase logged for paywall_copy \(paywall.variant)")
        }

        Button("Withdraw consent and clear data") {
            experiments.setEnabled(false)
            Task {
                await experiments.clearData()
                demoState.appendLog("[experiments] disabled and cleared")
            }
        }

        Button("Give consent") {
            experiments.setEnabled(true)
            demoState.appendLog("[experiments] enabled")
        }
    }
}

#Preview {
    ContentView(title: "Detour Example")
}
