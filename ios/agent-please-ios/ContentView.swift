import AgentPleaseFeature
import SwiftUI

struct ContentView: View {
    var body: some View {
        #if DEBUG
        if ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_BILLING_TEST"
        ] == "1" {
            NavigationStack {
                BillingTestScreen()
            }
        } else {
            AgentPleaseRootView()
        }
        #else
        AgentPleaseRootView()
        #endif
    }
}

#Preview {
    ContentView()
}
