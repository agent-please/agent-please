import Foundation
import Testing
@testable import AgentPleaseFeature

@MainActor
struct AppUpdateMachineTests {
    @Test
    func appearedChecksTheAppStore() {
        let transition = AppUpdateMachine.transition(
            from: .idle,
            on: .appeared
        )

        #expect(transition.state == .checking)
        #expect(transition.effect == .checkForUpdate)
    }

    @Test(arguments: [AppUpdateMachine.State.upToDate, .failed(message: "offline")])
    func foregroundingRechecksAfterAnOldResultOrFailure(state: AppUpdateMachine.State) {
        let transition = AppUpdateMachine.transition(from: state, on: .foregrounded)

        #expect(transition.state == .checking)
        #expect(transition.effect == .checkForUpdate)
    }

    @Test(arguments: [AppUpdateMachine.State.checking, .available(latestVersion: 66), .dismissed])
    func foregroundingDoesNotDuplicateACheckOrAlert(state: AppUpdateMachine.State) {
        let transition = AppUpdateMachine.transition(from: state, on: .foregrounded)

        #expect(transition.state == state)
        #expect(transition.effect == nil)
    }

    @Test
    func newerStoreVersionShowsTheNudge() {
        let transition = AppUpdateMachine.transition(
            from: .checking,
            on: .checkSucceeded(
                latestVersion: 7,
                currentVersion: 5
            )
        )

        #expect(transition.state == .available(latestVersion: 7))
        #expect(transition.effect == nil)
    }

    @Test
    func currentOrOlderStoreVersionIsUpToDate() {
        for latestVersion in [5, 4] {
            let transition = AppUpdateMachine.transition(
                from: .checking,
                on: .checkSucceeded(
                    latestVersion: latestVersion,
                    currentVersion: 5
                )
            )

            #expect(transition.state == .upToDate)
        }
    }

    @Test
    func updateRequestOpensTheAppStoreAndDismisses() {
        let transition = AppUpdateMachine.transition(
            from: .available(latestVersion: 7),
            on: .updateRequested
        )

        #expect(transition.state == .dismissed)
        #expect(transition.effect == .openAppStore)
    }

    @Test
    func dismissingKeepsTheAppUsable() {
        let transition = AppUpdateMachine.transition(
            from: .available(latestVersion: 7),
            on: .dismissed
        )

        #expect(transition.state == .dismissed)
        #expect(transition.effect == nil)
    }

    @Test
    func failedCheckCanBeDismissed() {
        let transition = AppUpdateMachine.transition(
            from: .checking,
            on: .checkFailed("offline")
        )
        #expect(transition.state == .failed(message: "offline"))

        let dismissed = AppUpdateMachine.transition(
            from: transition.state,
            on: .dismissed
        )
        #expect(dismissed.state == .dismissed)
    }
}