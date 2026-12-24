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
        } else if ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_STORAGE_TEST"
        ] == "1" {
            let user = PasskeyUser(
                id: "storage-test", name: "Storage Test", displayName: "Storage Test"
            )
            AgentPleaseRootView(
                authMachine: AuthMachine(state: .authenticated(user)),
                homeMachine: HomeMachine(
                    state: .signedIn(user),
                    actors: HomeMachine.Actors(endSession: {})
                ),
                appUpdateMachine: AppUpdateMachine(
                    currentVersion: 0,
                    state: .upToDate,
                    actors: .init(checkForUpdate: { 0 }, openAppStore: {})
                )
            )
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
