import XCTest

@MainActor
final class LiveActivityIntentUITests: XCTestCase {
    func testEndIntentReachesTheApp() async throws {
        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_LIVE_ACTIVITY_TEST"] = "1"
        app.launch()

        let status = app.staticTexts["live-activity-test-status"]
        XCTAssertTrue(
            status.waitForExistence(timeout: 20),
            "The Live Activity test harness did not start"
        )
        let active = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == 'Active'"),
            object: status
        )
        await fulfillment(of: [active], timeout: 20)

        XCUIDevice.shared.press(.home)
        let suspended = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "state == %d",
                XCUIApplication.State.runningBackground.rawValue
            ),
            object: app
        )
        await fulfillment(of: [suspended], timeout: 20)

        let springboard = XCUIApplication(
            bundleIdentifier: "com.apple.springboard"
        )
        let liveActivity = springboard.descendants(
            matching: .any
        ).matching(
            NSPredicate(
                format: "identifier IN {'regular.view', 'minimal.view'}"
            )
        ).firstMatch
        guard liveActivity.waitForExistence(timeout: 10) else {
            throw XCTSkip(
                "The device does not expose a Dynamic Island."
            )
        }
        liveActivity.press(forDuration: 1.0)
        let endFromIsland = springboard.buttons["End"]
        XCTAssertTrue(
            endFromIsland.waitForExistence(timeout: 10),
            "The expanded Dynamic Island did not offer End"
        )
        endFromIsland.tap()

        let activityStatus = springboard.staticTexts["Listening"]
        let activityDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: activityStatus
        )
        await fulfillment(of: [activityDismissed], timeout: 10)

        app.activate()
        let endRequested = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == 'End Requested'"),
            object: status
        )
        await fulfillment(of: [endRequested], timeout: 10)
    }
}