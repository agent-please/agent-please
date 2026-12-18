import notify
import XCTest

@MainActor
final class PasskeyUITests: XCTestCase {
    func testPasskeySignInWithSimulatorFaceID() throws {
        let app = XCUIApplication()
        app.launch()

        let continueButton = app.buttons["Continue with passkey"]
        XCTAssertTrue(
            continueButton.waitForExistence(timeout: 20),
            "The passkey sign-in button did not appear"
        )
        continueButton.tap()

        let authenticationUI = XCUIApplication(
            bundleIdentifier: "com.apple.AuthenticationServicesUI"
        )
        let useSelectedPasskey = authenticationUI.buttons[
            "Use Selected Passkey"
        ]
        XCTAssertTrue(
            useSelectedPasskey.waitForExistence(timeout: 20),
            "The native passkey selection modal did not appear"
        )
        useSelectedPasskey.tap()
        let signedIn = app.staticTexts["Signed in with your passkey."]
        let deadline = Date().addingTimeInterval(60)
        while !signedIn.exists, Date() < deadline {
            notify_post("com.apple.BiometricKit_Sim.pearl.match")
            _ = signedIn.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(
            signedIn.exists,
            "Simulator Face ID did not complete passkey sign-in"
        )

        let startLiveConversation = app.buttons[
            "Start live conversation"
        ]
        XCTAssertTrue(
            startLiveConversation.waitForExistence(timeout: 20),
            "The signed-in home screen did not appear"
        )
        guard ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_LIVE_PROVIDER_TEST"
        ] == "1" else {
            return
        }
        startLiveConversation.tap()

        let agentPFace = app.images["Agent P the panda"]
        XCTAssertTrue(
            agentPFace.waitForExistence(timeout: 20),
            "The live conversation did not show Agent P"
        )
        XCTAssertFalse(app.staticTexts["Gemini Live"].exists)
        XCTAssertFalse(app.staticTexts["Amazon Nova Sonic"].exists)
        XCTAssertFalse(app.staticTexts["Azure GPT Live"].exists)

        let shareScreen = app.buttons["Share screen"]
        let shareScreenExists = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"),
            object: shareScreen
        )
        let insufficientCredits = app.staticTexts[
            "This conversation requires 1 credit. "
                + "Your balance is 0 credits."
        ]
        let insufficientCreditsExists = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"),
            object: insufficientCredits
        )
        _ = XCTWaiter.wait(
            for: [shareScreenExists, insufficientCreditsExists],
            timeout: 20
        )
        if insufficientCredits.exists {
            throw XCTSkip(
                "The shared UI-test account has no prepaid credits."
            )
        }
        XCTAssertTrue(
            shareScreen.exists,
            "The live conversation did not offer screen sharing"
        )
        #if targetEnvironment(simulator)
        shareScreen.tap()

        let retryScreenSharing = app.buttons["Retry screen sharing"]
        XCTAssertTrue(
            retryScreenSharing.waitForExistence(timeout: 20),
            "The simulator did not surface the unavailable capture state"
        )
        #endif
    }
}