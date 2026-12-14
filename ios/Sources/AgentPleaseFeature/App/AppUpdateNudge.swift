import SwiftUI

extension View {
    public func appUpdateNudge(
        _ machine: AppUpdateMachine
    ) -> some View {
        alert(
            "Update available",
            isPresented: Binding(
                get: {
                    if case .available = machine.state {
                        true
                    } else {
                        false
                    }
                },
                set: { isPresented in
                    if !isPresented {
                        machine.send(.dismissed)
                    }
                }
            )
        ) {
            Button("Later", role: .cancel) {
                machine.send(.dismissed)
            }
            Button("Update") {
                machine.send(.updateRequested)
            }
        } message: {
            if case let .available(latestVersion) = machine.state {
                Text(
                    "Agent Please \(latestVersion) is available on the App Store."
                )
            } else {
                Text("A newer version of Agent Please is available.")
            }
        }
    }
}

#Preview("Update available") {
    Text("Home")
        .appUpdateNudge(
            AppUpdateMachine(
                currentVersion: 5,
                state: .available(latestVersion: 7),
                actors: AppUpdateMachine.Actors(
                    checkForUpdate: { 7 },
                    openAppStore: {}
                )
            )
        )
}