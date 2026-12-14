import XCTest

@MainActor
final class AppUpdateUITests: XCTestCase {
    func testRecommendedUpdateCanBeDismissed() {
        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_FORCE_UPDATE_VERSION"] = "7"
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
}
