import notify
import XCTest

@MainActor
final class LiveStartupUITests: XCTestCase {
    func testShareFolderPickerRunsRealFileTools() {
        let app = XCUIApplication()
        app.launchArguments.append("--shared-folder-ui-test")
        app.launchEnvironment["AGENT_PLEASE_ARTIFACT_TEST_USER"] = UUID().uuidString
        app.launch()

        let start = app.buttons["Start live conversation"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.buttons["Mute microphone"].waitForExistence(timeout: 10))
        app.buttons["Share a folder"].tap()
        let browse = app.buttons["Browse"].firstMatch
        if browse.waitForExistence(timeout: 3) { browse.tap() }
        let localFiles = app.staticTexts["On My iPhone"].firstMatch
        if localFiles.waitForExistence(timeout: 3) { localFiles.tap() }
        let fixtureFolder = app.cells["untitled folder, Folder"].firstMatch
        if !fixtureFolder.exists {
            app.buttons["TopOverflowBarButtonItem"].tap()
            let newFolder = app.descendants(matching: .any).matching(identifier: "New Folder").firstMatch
            XCTAssertTrue(newFolder.waitForExistence(timeout: 5), app.debugDescription)
            newFolder.tap()
            let done = app.buttons["Done"].firstMatch
            if done.exists { done.tap() }
        }
        guard fixtureFolder.waitForExistence(timeout: 5), fixtureFolder.isHittable else {
            XCTFail("The simulator Files fixture folder is unavailable.")
            return
        }
        fixtureFolder.tap()
        let open = app.buttons["Open"].firstMatch
        guard open.waitForExistence(timeout: 5) else {
            XCTFail(app.debugDescription)
            return
        }
        open.tap()
        XCTAssertTrue(app.staticTexts["Verified shared fixture"].waitForExistence(timeout: 10), app.debugDescription)

        app.navigationBars["Live conversation"].buttons.firstMatch.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.buttons["Mute microphone"].waitForExistence(timeout: 5))
        app.buttons["Read shared fixture again"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@", "Verified shared fixture after reopening"
        )).firstMatch.waitForExistence(timeout: 10))

        app.buttons["End conversation"].tap()
        app.buttons["Done"].tap()
        start.tap()
        XCTAssertTrue(app.buttons["Mute microphone"].waitForExistence(timeout: 5))
        app.buttons["Read shared fixture again"].tap()
        XCTAssertTrue(app.staticTexts["Previous share is unavailable"].waitForExistence(timeout: 10))
    }

    func testHomeAndHistoryReadTheRestoredWorkingFolder() {
        let app = XCUIApplication()
        app.launchArguments.append("--working-folder-history-test")
        app.launchEnvironment["AGENT_PLEASE_ARTIFACT_TEST_USER"] = UUID().uuidString
        app.launch()

        let conversation = app.staticTexts["Conversation from the working folder"].firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Your saved conversations will appear here."].exists)

        app.buttons["See all"].tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))
        XCTAssertTrue(conversation.isHittable)

        conversation.tap()
        let detailHeader = app.navigationBars["Conversation from the working folder"]
        XCTAssertTrue(detailHeader.waitForExistence(timeout: 5))
        XCTAssertEqual(detailHeader.buttons.count, 1)
        detailHeader.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts["Recent conversations"].waitForExistence(timeout: 5))
        XCTAssertTrue(conversation.isHittable)
    }

    func testArtifactToolPromptsContextuallyAndCanDeclineOrCancelFolderPicker() {
        let app = XCUIApplication()
        app.launchArguments.append("--artifact-ui-test")
        app.launchEnvironment["AGENT_PLEASE_ARTIFACT_TEST_USER"] = UUID().uuidString
        app.launch()

        let start = app.buttons["Start live conversation"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        let prompt = app.staticTexts["Save conversation artifact?"]
        let request = app.buttons["Request test artifact"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Mute microphone"].waitForExistence(timeout: 10))
        XCTAssertFalse(prompt.exists)
        request.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "notes.md")).firstMatch.exists)
        app.buttons["Not now"].tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Started saving an artifact"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Cancelled: saving an artifact"].waitForExistence(timeout: 5))

        request.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        app.buttons["Choose working folder"].tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))

        app.buttons["End conversation"].tap()
        app.buttons["Done"].tap()
        app.tabBars.buttons["Conversations"].tap()
        let stored = app.buttons.containing(.staticText, identifier: "Conversation").firstMatch
        XCTAssertTrue(stored.waitForExistence(timeout: 10))
        stored.tap()
        XCTAssertTrue(app.staticTexts["Cancelled: saving an artifact"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Continue with context"].tap()
        XCTAssertTrue(app.buttons["Mute microphone"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Cancelled: saving an artifact"].firstMatch.waitForExistence(timeout: 5))
    }

    func testWorkingFolderPickerOpensCancelsAndReopens() {
        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_STORAGE_TEST"] = "1"
        app.launch()

        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        selectSettingsSection(app, "Conversations and files")
        let chooseFolder = app.buttons["Choose working folder"]
        XCTAssertTrue(chooseFolder.waitForExistence(timeout: 10))
        if !chooseFolder.isHittable { app.swipeUp() }
        chooseFolder.tap()

        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(chooseFolder.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["The folder picker was cancelled."].exists)

        chooseFolder.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
    }

    func testDevicesTabOpensFromTheSignedInShell() {
        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_STORAGE_TEST"] = "1"
        app.launch()

        let devices = app.tabBars.buttons["Devices"]
        XCTAssertTrue(devices.waitForExistence(timeout: 10))
        devices.tap()
        XCTAssertTrue(
            app.navigationBars["Devices"].waitForExistence(timeout: 5),
            "The devices tab did not open"
        )
        XCTAssertTrue(
            app.staticTexts["Looking for your devices…"].exists
                || app.staticTexts["No connected devices"].exists
                || app.buttons["Try Again"].exists,
            "The devices tab did not render its connection state"
        )
    }

    func testSettingsCategoriesOpenOneSectionAtATime() {
        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_STORAGE_TEST"] = "1"
        app.launch()

        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertFalse(app.textFields["Account name"].exists)
        XCTAssertFalse(app.buttons["Link a device"].exists)

        selectSettingsSection(app, "Devices and session")
        XCTAssertTrue(app.buttons["Link a device"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["Account name"].exists)
        app.navigationBars["Devices and session"].buttons.firstMatch.tap()

        selectSettingsSection(app, "Conversations and files")
        XCTAssertTrue(
            app.buttons["Choose working folder"].waitForExistence(timeout: 5)
        )
        XCTAssertFalse(app.buttons["Link a device"].exists)
        app.navigationBars["Conversations and files"].buttons.firstMatch.tap()

        selectSettingsSection(app, "Support and legal")
        XCTAssertTrue(
            app.links["Privacy policy"].waitForExistence(timeout: 5)
        )
        XCTAssertFalse(app.buttons["Choose working folder"].exists)
        app.navigationBars["Support and legal"].buttons.firstMatch.tap()

        selectSettingsSection(app, "Danger zone")
        XCTAssertTrue(
            app.buttons["Delete account"].waitForExistence(timeout: 5)
        )
        XCTAssertFalse(app.links["Privacy policy"].exists)
    }

    func testLiveConversationStartsAndReportsScreenCaptureUnavailable() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator-only autonomous sign-in coverage")
        #else
        let app = XCUIApplication()
        app.launch()

        let continueButton = app.buttons["Continue with passkey"]
        if continueButton.waitForExistence(timeout: 5) {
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
            let signedIn = app.buttons["Start live conversation"]
            let deadline = Date().addingTimeInterval(60)
            while !signedIn.exists, Date() < deadline {
                notify_post("com.apple.BiometricKit_Sim.pearl.match")
                _ = signedIn.waitForExistence(timeout: 1)
            }
        }

        let startLiveConversation = app.buttons[
            "Start live conversation"
        ]
        XCTAssertTrue(
            startLiveConversation.waitForExistence(timeout: 60),
            "The signed-in home screen did not appear"
        )
        if app.descendants(matching: .any)["Credits: 0"]
            .waitForExistence(timeout: 10) {
            throw XCTSkip(
                "The shared UI-test account has no prepaid credits."
            )
        }
        XCTAssertTrue(app.tabBars.buttons["Home"].exists)
        XCTAssertTrue(app.tabBars.buttons["Conversations"].exists)
        XCTAssertTrue(app.tabBars.buttons["Devices"].exists)
        XCTAssertTrue(app.tabBars.buttons["Settings"].exists)
        guard ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_LIVE_PROVIDER_TEST"
        ] == "1" else {
            return
        }
        let startedAt = Date()
        startLiveConversation.tap()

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
        await fulfillment(
            of: [shareScreenExists, insufficientCreditsExists],
            timeout: 90
        )
        if insufficientCredits.exists {
            throw XCTSkip(
                "The shared UI-test account has no prepaid credits."
            )
        }
        XCTAssertTrue(
            shareScreen.exists,
            "The live conversation did not become ready"
        )
        XCTAssertLessThanOrEqual(
            shareScreen.frame.width,
            112,
            "Screen sharing should use a compact action button"
        )
        XCTAssertLessThanOrEqual(
            shareScreen.frame.height,
            112,
            "Screen sharing should use a compact action button"
        )

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(
            app.buttons["Start live conversation"]
                .waitForExistence(timeout: 10),
            "The live conversation did not return home"
        )
        app.buttons["Start live conversation"].tap()
        XCTAssertTrue(
            app.buttons["End conversation"].waitForExistence(timeout: 10),
            "Returning to a live conversation showed a new session"
        )

        XCTAssertFalse(
            app.buttons["Share app only"].exists,
            "Screen sharing should offer the full-display capture path"
        )
        XCTAssertTrue(
            app.buttons["Share camera"].waitForExistence(timeout: 20),
            "The live conversation did not offer camera sharing"
        )
        let startupDuration = Date().timeIntervalSince(startedAt)
        print(
            "Live conversation became ready in "
            + "\(startupDuration) seconds"
        )
        XCTAssertLessThan(
            startupDuration,
            15,
            "Live conversation startup took \(startupDuration) seconds"
        )

        shareScreen.tap()
        let retryScreenSharing = app.buttons["Retry screen sharing"]
        XCTAssertTrue(
            retryScreenSharing.waitForExistence(timeout: 20),
            "The simulator did not surface the unavailable capture state"
        )

        let muteMicrophone = app.buttons["Mute microphone"]
        XCTAssertTrue(
            muteMicrophone.waitForExistence(timeout: 20),
            "The live conversation did not offer microphone mute"
        )
        muteMicrophone.tap()
        let unmuteMicrophone = app.buttons["Unmute microphone"]
        XCTAssertTrue(
            unmuteMicrophone.waitForExistence(timeout: 20),
            "Muting did not change the control to unmute"
        )
        unmuteMicrophone.tap()
        XCTAssertTrue(
            muteMicrophone.waitForExistence(timeout: 20),
            "Unmuting did not restore the microphone control"
        )

        XCUIDevice.shared.press(.home)
        let springBoard = XCUIApplication(
            bundleIdentifier: "com.apple.springboard"
        )
        let liveActivityControl = springBoard.otherElements["regular.view"]
        let hasDynamicIsland = liveActivityControl.waitForExistence(
            timeout: 5
        )
        if hasDynamicIsland {
            liveActivityControl.press(forDuration: 1.0)
            let muteFromIsland = springBoard.buttons["Mute"]
            XCTAssertTrue(
                muteFromIsland.waitForExistence(timeout: 10),
                "The expanded Dynamic Island did not offer mute"
            )
            muteFromIsland.tap()
            app.activate()
            XCTAssertTrue(
                app.buttons["Unmute microphone"].waitForExistence(
                    timeout: 20
                ),
                "Muting from the Dynamic Island did not update the app"
            )
        }
        if !hasDynamicIsland {
            app.activate()
        }

        XCTAssertFalse(
            app.buttons["Interrupt"].exists,
            "The live conversation should not expose an interrupt button"
        )

        if hasDynamicIsland {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(
                liveActivityControl.waitForExistence(timeout: 10),
                "The Dynamic Island did not remain available"
            )
            liveActivityControl.press(forDuration: 1.0)
            let endFromIsland = springBoard.buttons["End"]
            XCTAssertTrue(
                endFromIsland.waitForExistence(timeout: 10),
                "The expanded Dynamic Island did not offer end"
            )
            endFromIsland.tap()
            let activityDisappeared = expectation(
                for: NSPredicate(format: "exists == false"),
                evaluatedWith: liveActivityControl
            )
            await fulfillment(of: [activityDisappeared], timeout: 10)
            app.activate()
            if app.buttons["Done"].waitForExistence(timeout: 10) {
                app.buttons["Done"].tap()
            }
            XCTAssertTrue(
                app.tabBars.buttons["Settings"].waitForExistence(
                    timeout: 20
                ),
                "Ending from the Dynamic Island did not end the conversation"
            )
        } else {
            app.buttons["End conversation"].tap()
            app.buttons["Done"].tap()
            XCTAssertTrue(
                app.tabBars.buttons["Settings"].waitForExistence(
                    timeout: 10
                ),
                "The tab bar did not return after ending the conversation"
            )
        }
        app.tabBars.buttons["Settings"].tap()
        selectSettingsSection(app, "Devices and session")
        XCTAssertTrue(app.buttons["Link a device"].exists)
        XCTAssertTrue(app.buttons["Sign out"].exists)
        app.navigationBars["Devices and session"].buttons.firstMatch.tap()
        let backButton = app.buttons["Back"]
        XCTAssertTrue(
            backButton.waitForExistence(timeout: 5),
            "The settings tab did not offer a back control"
        )
        backButton.tap()
        XCTAssertTrue(
            app.buttons["Start live conversation"]
                .waitForExistence(timeout: 10),
            "The settings back control did not return home"
        )

        app.tabBars.buttons["Conversations"].tap()
        XCTAssertTrue(
            app.navigationBars["History"].waitForExistence(timeout: 10),
            "The conversations tab did not show history"
        )

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(
            app.buttons["Start live conversation"]
                .waitForExistence(timeout: 10)
        )

        app.tabBars.buttons["Devices"].tap()
        XCTAssertTrue(
            app.navigationBars["Devices"].waitForExistence(timeout: 10),
            "The devices tab did not show connected devices"
        )

        app.tabBars.buttons["Settings"].tap()
        selectSettingsSection(app, "Account")
        let creditsButton = app.buttons["Credits and billing"]
        if !creditsButton.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(
            creditsButton.waitForExistence(timeout: 5),
            "The credits and billing entry was not available"
        )
        creditsButton.tap()
        XCTAssertTrue(
            app.navigationBars["Credits"].waitForExistence(timeout: 10),
            "The credits screen did not open"
        )
        #endif
    }

    private func selectSettingsSection(
        _ app: XCUIApplication,
        _ title: String
    ) {
        let option = app.buttons[title]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }
}
