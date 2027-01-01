import XCTest
@testable import DaemonInstaller

final class InstallerMachineTests: XCTestCase {
    func testInstallLifecycleOpensDevicesAfterSuccess() async {
        let machine = InstallerMachine()

        let installing = await machine.send(.installRequested)
        XCTAssertEqual(installing.state, .installing)
        XCTAssertEqual(installing.effects, [.installDaemon])

        let completed = await machine.send(.installSucceeded)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.effects, [.openDevices])
    }

    func testFailureCanBeRetried() async {
        let machine = InstallerMachine()
        _ = await machine.send(.installRequested)

        let failed = await machine.send(.installFailed("The sign-in callback timed out."))
        XCTAssertEqual(failed.state, .failed("The sign-in callback timed out."))
        XCTAssertEqual(failed.effects, [])

        let retrying = await machine.send(.installRequested)
        XCTAssertEqual(retrying.state, .installing)
        XCTAssertEqual(retrying.effects, [.installDaemon])
    }

    func testCancelRequestsQuitWithoutChangingState() async {
        let machine = InstallerMachine()

        let transition = await machine.send(.cancelRequested)
        XCTAssertEqual(transition.state, .ready)
        XCTAssertEqual(transition.effects, [.quit])
    }

    func testOpenDevicesFromCompletedState() async {
        let transition = InstallerMachine.transition(
            from: .completed,
            on: .openDevicesRequested
        )
        XCTAssertEqual(transition.state, .completed)
        XCTAssertEqual(transition.effects, [.openDevices])
    }
}
