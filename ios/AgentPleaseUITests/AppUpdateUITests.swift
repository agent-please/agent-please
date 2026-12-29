import XCTest

@MainActor
final class AppUpdateUITests: XCTestCase {
    func testRecommendedUpdateCanBeDismissed() {
        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_FORCE_UPDATE_VERSION"] = "999999"
        app.launch()

        let updateAlert = app.alerts["Update available"]
        XCTAssertTrue(
            updateAlert.waitForExistence(timeout: 10),
            "The recommended update alert did not appear"
        )
        updateAlert.buttons["Later"].tap()
        XCTAssertFalse(
            updateAlert.exists,
            "The recommended update alert should be dismissible"
        )
    }

    func testLiveAppStoreLookupShowsRecommendedUpdate() throws {
        guard let expectedVersion = ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_LIVE_UPDATE_EXPECTED_VERSION"
        ] else {
            throw XCTSkip("Set the expected public App Store version to run the live lookup")
        }
        let app = XCUIApplication()
        app.launch()

        let updateAlert = app.alerts["Update available"]
        XCTAssertTrue(updateAlert.waitForExistence(timeout: 30))
        XCTAssertTrue(updateAlert.staticTexts[
            "Agent Please \(expectedVersion) is available on the App Store."
        ].exists)
    }
}
