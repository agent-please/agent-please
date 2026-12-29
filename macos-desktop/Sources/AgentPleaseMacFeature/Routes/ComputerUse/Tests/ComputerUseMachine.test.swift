import CoreGraphics
import Foundation
import OpenAPIRuntime
import Testing

@testable import AgentPleaseMacFeature

private let testApp = ComputerUseMachine.AppIdentity(
    bundleID: "com.example.editor",
    name: "Editor",
    processIdentifier: 42
)

private func element(
    id: String = "0.1",
    title: String? = nil,
    value: String? = nil,
    frame: ComputerUseMachine.Rect? = nil,
    secure: Bool = false
) -> ComputerUseMachine.Element {
    ComputerUseMachine.Element(
        id: id,
        role: "AXButton",
        title: title,
        value: value,
        frame: frame,
        actions: ["AXPress"],
        isSecure: secure
    )
}

private func observation(
    elements: [ComputerUseMachine.Element] = [],
    focusedElementID: String? = nil,
    screenshotJPEG: Data? = nil
) -> ComputerUseMachine.Observation {
    ComputerUseMachine.Observation(
        app: testApp,
        windowTitle: "Document",
        focusedElementID: focusedElementID,
        elements: elements,
        screenshotJPEG: screenshotJPEG
    )
}

private func request(
    allowedRisks: Set<ComputerUseMachine.Risk> = [],
    allowedBundleIDs: Set<String> = ["com.example.editor"]
) -> ComputerUseMachine.Request {
    ComputerUseMachine.Request(
        id: "run-1",
        goal: "Save the document",
        allowedRisks: allowedRisks,
        allowedBundleIDs: allowedBundleIDs
    )
}

private actor DecisionScript {
    private var decisions: [ComputerUseMachine.Decision]

    init(_ decisions: [ComputerUseMachine.Decision]) {
        self.decisions = decisions
    }

    func next() -> ComputerUseMachine.Decision {
        guard !decisions.isEmpty else {
            return .done("Finished")
        }
        return decisions.removeFirst()
    }
}

private actor PerformRecorder {
    private(set) var actions: [ComputerUseMachine.Action] = []

    func record(_ action: ComputerUseMachine.Action) {
        actions.append(action)
    }
}

private func waitForState(
    _ machine: ComputerUseMachine,
    predicate: @escaping @Sendable (ComputerUseMachine.State) -> Bool
) async -> Bool {
    for _ in 0..<500 {
        if await predicate(machine.state) {
            return true
        }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return await predicate(machine.state)
}

@Test
func startingObservesTheTargetApplication() {
    let started = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    guard case let .running(run) = started.state else {
        Issue.record("Expected a running computer-use session")
        return
    }
    #expect(run.request.goal == "Save the document")
    #expect(
        started.effects == [
            .startMonitoring(runID: "run-1"),
            .observe(
                runID: "run-1",
                targetBundleID: nil,
                includeScreenshot: false
            ),
        ]
    )
}

@Test
func observationRequestsPermissionForANewApplication() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request(allowedBundleIDs: []))
    )
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(observation(elements: [element()]))
        )
    )
    guard case let .requestingAppPermission(_, app) = observed.state else {
        Issue.record("Expected an app permission request")
        return
    }
    #expect(app == testApp)
    #expect(
        observed.effects == [
            .requestAppPermission(runID: "run-1", testApp)
        ]
    )

    let permitted = ComputerUseMachine.transition(
        from: observed.state,
        on: .appPermissionResolved(runID: "run-1", true)
    )
    guard case let .running(run) = permitted.state else {
        Issue.record("Expected the session to resume")
        return
    }
    #expect(run.approvedBundleIDs.contains(testApp.bundleID))
    guard case let .decide(
            runID,
            permittedRequest,
            permittedObservation,
            _,
            _
        )? = permitted.effects.first
        else {
            Issue.record("Expected a decision effect")
            return
        }
        #expect(runID == "run-1")
        #expect(permittedRequest == request(allowedBundleIDs: []))
        #expect(permittedObservation.app == testApp)
        #expect(permittedObservation.elements == [element()])
}

@Test
func consequentialActionsRequireConfirmation() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(observation(elements: [element(title: "Send")]))
        )
    )
    let decided = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(
            runID: "run-1",
            .success(.act(.press(elementID: "0.1")))
        )
    )
    guard case let .confirming(_, pending) = decided.state else {
        Issue.record("Expected confirmation")
        return
    }
    #expect(pending.risk == .send)
    #expect(decided.effects.isEmpty)

    let approved = ComputerUseMachine.transition(
        from: decided.state,
        on: .confirmationResolved(runID: "run-1", true)
    )
    guard case let .acting(run) = approved.state else {
        Issue.record("Expected the approved action to execute")
        return
    }
    #expect(run.lastAction == .press(elementID: "0.1"))
    #expect(
        approved.effects == [
            .perform(runID: "run-1", .press(elementID: "0.1"))
        ]
    )
}

@Test
func safeActionsExecuteAndReobserve() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(observation(elements: [element(title: "Save")]))
        )
    )
    let acting = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(
            runID: "run-1",
            .success(.act(.press(elementID: "0.1")))
        )
    )
    let acted = ComputerUseMachine.transition(
        from: acting.state,
        on: .actionPerformed(runID: "run-1", .success(true))
    )
    guard case let .verifying(run) = acted.state else {
        Issue.record("Expected the action to be verified")
        return
    }
    #expect(run.step == 1)
    #expect(run.observation == nil)
    #expect(
        acted.effects == [
            .verify(
                runID: "run-1",
                .press(elementID: "0.1"),
                targetBundleID: nil,
                includeScreenshot: false
            )
        ]
    )

    let verifiedObservation = observation(
        elements: [element(title: "Saved")]
    )
    let verified = ComputerUseMachine.transition(
        from: acted.state,
        on: .actionVerified(
            runID: "run-1",
            .success(verifiedObservation)
        )
    )
    guard case let .running(verifiedRun) = verified.state else {
        Issue.record("Expected the session to continue")
        return
    }
    #expect(verifiedRun.observation?.elements == [element(title: "Saved")])
    #expect(
        verified.effects == [
            .decide(
                runID: "run-1",
                request(),
                verifiedObservation,
                1,
                .press(elementID: "0.1")
            )
        ]
    )
}

@Test
func decisionsCanFinishRequestInputOrEscalate() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(observation())
        )
    )
    let completed = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(runID: "run-1", .success(.done("Saved")))
    )
    #expect(completed.state == .completed("Saved"))

    let needsInput = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(
            runID: "run-1",
            .success(.needsInput("Which document?"))
        )
    )
    #expect(needsInput.state == .needsInput("Which document?"))

    let escalated = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(
            runID: "run-1",
            .success(.escalate("The screen is ambiguous"))
        )
    )
    #expect(escalated.state == .escalated("The screen is ambiguous"))
}

@Test
func stopAndUserInterventionEndTheSession() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    #expect(
        ComputerUseMachine.transition(
            from: running.state,
            on: .stopRequested
        ).state == .stopped
    )
    let intervention = ComputerUseMachine.transition(
        from: running.state,
        on: .userIntervened(runID: "run-1")
    )
    #expect(intervention.state == .stopped)
    #expect(
        intervention.effects == [
            .stopMonitoring(runID: "run-1")
        ]
    )
}

@Test
func instantCommandsSkipTheDecisionModel() {
    #expect(
        ComputerUseMachine.instantDecision(
            for: ComputerUseMachine.Request(goal: "scroll down"),
            step: 0
        ) == .act(.scroll(direction: "down", amount: 3))
    )
    #expect(
        ComputerUseMachine.instantDecision(
            for: ComputerUseMachine.Request(goal: "open Safari"),
            step: 0
        ) == .act(.openApplication(bundleID: "com.apple.Safari"))
    )
    #expect(
        ComputerUseMachine.instantDecision(
            for: ComputerUseMachine.Request(goal: "open Safari"),
            step: 1
        ) == .done("Completed open Safari")
    )
    let search = ComputerUseMachine.instantDecision(
        for: ComputerUseMachine.Request(goal: "search for swift concurrency"),
        step: 0
    )
    guard case let .act(.openURL(url)) = search else {
        Issue.record("Expected a search URL action")
        return
    }
    #expect(url.absoluteString.contains("google.com/search"))
    #expect(url.absoluteString.contains("swift%20concurrency"))
}

@Test
func terminalStatesCanStartAnotherRun() {
    let restarted = ComputerUseMachine.transition(
        from: .completed("Done"),
        on: .start(request())
    )
    guard case .running = restarted.state else {
        Issue.record("Expected a new run")
        return
    }
    #expect(
        restarted.effects == [
            .startMonitoring(runID: "run-1"),
            .observe(
                runID: "run-1",
                targetBundleID: nil,
                includeScreenshot: false
            ),
        ]
    )
}

@Test
func typingIntoSecureFieldsRequiresCredentialApproval() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    let secure = element(id: "0.2", secure: true)
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(observation(elements: [secure], focusedElementID: "0.2"))
        )
    )
    let decided = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(
            runID: "run-1",
            .success(.act(.typeText("secret")))
        )
    )
    guard case let .confirming(_, pending) = decided.state else {
        Issue.record("Expected credential confirmation")
        return
    }
    #expect(pending.risk == .credentials)
}

@Test
func instantNavigationWaitsForTheTargetApplication() {
    let safari = ComputerUseMachine.AppIdentity(
        bundleID: "com.apple.Safari",
        name: "Safari",
        processIdentifier: 99
    )
    let safariObservation = ComputerUseMachine.Observation(
        app: safari,
        windowTitle: "Start Page",
        focusedElementID: nil,
        elements: [],
        screenshotJPEG: nil
    )
    let request = ComputerUseMachine.Request(
        id: "run-1",
        goal: "open Safari",
        sourceBundleID: "com.example.agent"
    )
    #expect(
        ComputerUseMachine.instantDecision(
            for: request,
            step: 1,
            observation: safariObservation
        ) == .done("Opened Safari")
    )
    #expect(
        ComputerUseMachine.instantDecision(
            for: request,
            step: 1,
            observation: observation()
        ) == .act(.openApplication(bundleID: "com.apple.Safari"))
    )
    guard case .escalate = ComputerUseMachine.instantDecision(
        for: request,
        step: 3,
        observation: observation()
    ) else {
        Issue.record("Expected repeated navigation failure to escalate")
        return
    }
}

@Test
func accessibilityPoorScreensRequestOneVisionObservationPerStep() {
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(observation())
        )
    )
    guard case let .running(run) = observed.state else {
        Issue.record("Expected a vision fallback observation")
        return
    }
    #expect(run.visionRequestedStep == 0)
    #expect(
        observed.effects == [
            .observe(
                runID: "run-1",
                targetBundleID: nil,
                includeScreenshot: true
            )
        ]
    )

    let screenshot = Data([0xFF, 0xD8, 0xFF])
    let visionObservation = observation(screenshotJPEG: screenshot)
    let observedWithVision = ComputerUseMachine.transition(
        from: observed.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(visionObservation)
        )
    )
    guard case .running = observedWithVision.state else {
        Issue.record("Expected a decision after the vision observation")
        return
    }
    #expect(
        observedWithVision.effects == [
            .decide(
                runID: "run-1",
                request(),
                visionObservation,
                0,
                nil
            )
        ]
    )
}

@Test
func visionClickChoicesMapToScreenCoordinates() {
    let decision = ComputerUseDecisionClient.decision(
        forChoice: "click:500,250",
        request: request(),
        observation: observation()
    )
    guard case let .act(.clickPoint(x, y)) = decision else {
        Issue.record("Expected a click action")
        return
    }
    let bounds = CGDisplayBounds(CGMainDisplayID())
    #expect(abs(x - (bounds.minX + bounds.width / 2)) < 0.001)
    #expect(abs(y - (bounds.minY + bounds.height / 4)) < 0.001)
}

@Test
func clickingAConsequentialControlRequiresConfirmation() {
    let frame = ComputerUseMachine.Rect(
        x: 10,
        y: 10,
        width: 100,
        height: 40
    )
    let running = ComputerUseMachine.transition(
        from: .idle,
        on: .start(request())
    )
    let observed = ComputerUseMachine.transition(
        from: running.state,
        on: .observationCaptured(
            runID: "run-1",
            .success(
                observation(
                    elements: [element(title: "Send", frame: frame)]
                )
            )
        )
    )
    let decided = ComputerUseMachine.transition(
        from: observed.state,
        on: .decisionMade(
            runID: "run-1",
            .success(.act(.clickPoint(x: 50, y: 20)))
        )
    )
    guard case let .confirming(_, pending) = decided.state else {
        Issue.record("Expected click confirmation")
        return
    }
    #expect(pending.risk == .send)
}

@Test
func decisionModelBuildsAndParsesActionChoices() {
    let textField = ComputerUseMachine.Element(
        id: "0.2",
        role: "AXTextField",
        title: "Search",
        value: nil,
        frame: nil,
        actions: [],
        isSecure: false
    )
    let criteria = ComputerUseDecisionClient.criteria(
        for: observation(elements: [element(title: "Go"), textField]),
        inputKeys: ["query"]
    )
    #expect(criteria["press:0.1"] == "Press Go")
    #expect(criteria["set:0.2:query"] == "Set Search to the query input")
    #expect(criteria["type:query"] == "Type the query input")
    #expect(criteria["scroll:down"] == "Scroll down")

    let press = ComputerUseDecisionClient.decision(
        forChoice: "press:0.1",
        request: request(),
        observation: observation(elements: [element(title: "Go")])
    )
    #expect(press == .act(.press(elementID: "0.1")))

    let setValue = ComputerUseDecisionClient.decision(
        forChoice: "set:0.2:query",
        request: ComputerUseMachine.Request(
            id: "run-1",
            goal: "Search",
            inputs: ["query": "swift"],
            allowedBundleIDs: ["com.example.editor"]
        ),
        observation: observation(elements: [textField])
    )
    #expect(
        setValue == .act(
            .setValue(elementID: "0.2", value: "swift")
        )
    )

    let type = ComputerUseDecisionClient.decision(
        forChoice: "type:query",
        request: ComputerUseMachine.Request(
            id: "run-1",
            goal: "Search",
            inputs: ["query": "swift"],
            allowedBundleIDs: ["com.example.editor"]
        ),
        observation: observation(elements: [textField])
    )
    #expect(type == .act(.typeText("swift")))

    let done = ComputerUseDecisionClient.decision(
        forChoice: "done",
        request: request(),
        observation: observation()
    )
    #expect(done == .done("Completed Save the document"))

    let unknown = ComputerUseDecisionClient.decision(
        forChoice: "unknown",
        request: request(),
        observation: observation()
    )
    guard case .escalate = unknown else {
        Issue.record("Expected an unknown choice to escalate")
        return
    }
}

@Test
func decisionAnswerContainerParsesChoice() throws {
    let json = #"{"next":{"type":"choice","choice":"press:0.1","probabilities":{}}}"#
    let container = try JSONDecoder().decode(
        OpenAPIObjectContainer.self,
        from: Data(json.utf8)
    )
    let answer = container.value["next"] as? [String: (any Sendable)?]
    #expect(answer?["choice"] as? String == "press:0.1")
}

@Test
func actorLoopObservesDecidesAndExecutes() async {
    let script = DecisionScript([
        .act(.press(elementID: "0.1")),
        .done("Saved"),
    ])
    let recorder = PerformRecorder()
    let machine = ComputerUseMachine(
        actors: ComputerUseMachine.Actors(
            observe: { _, _ in
                observation(elements: [element(title: "Save")])
            },
            decide: { _, _, _, _ in
                await script.next()
            },
            perform: { action in
                await recorder.record(action)
            },
            requestAppPermission: { _ in true }
        )
    )

    await machine.send(.start(request()))

    #expect(
        await waitForState(machine) { state in
            state == .completed("Saved")
        }
    )
    #expect(await recorder.actions == [.press(elementID: "0.1")])
}