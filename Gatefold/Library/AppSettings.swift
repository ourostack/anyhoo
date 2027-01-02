import OuroHX
import SwiftUI

/// What belongs to the whole app rather than to a book's page. The usage counts' switch stays its last row, and no other
/// screen mentions it: https://github.com/ourostack/.github/blob/main/agents/privacy-and-terms.md
struct AppSettings: View {
    @State private var counts = GatefoldTelemetry.shared.isOn

    var body: some View {
        OuroSwitch("Count how \(appName) gets used", isOn: $counts,
                   description: "It helps us fix things. Never what you read or who you are.")
            .accessibilityIdentifier("settings.counts")
            .onChange(of: counts) { _, on in GatefoldTelemetry.shared.isOn = on }
    }
}
