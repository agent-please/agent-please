import Testing
@testable import AgentPleaseFeature

struct LiveActivityMachineTests {
    @Test
    func statusUpdateRequestsActivityFromIdle() {
        var machine = LiveActivityMachine()

        let effects = machine.transition(
            .statusUpdated(status: "Listening", isMuted: false)
        )

        #expect(machine.state == .idle)
        #expect(machine.content.status == "Listening")
        #expect(machine.content.isMuted == false)
        #expect(effects == [.requestActivity])
    }

    @Test
    func activeStatusUpdateUpdatesExistingActivity() {
        var machine = LiveActivityMachine(state: .active)
        let initialEffects = machine.transition(
            .statusUpdated(status: "Listening", isMuted: false)
        )
        #expect(initialEffects == [.updateActivity])

        let effects = machine.transition(
            .statusUpdated(status: "Thinking…", isMuted: true)
        )

        #expect(machine.state == .active)
        #expect(machine.content.status == "Thinking…")
        #expect(machine.content.isMuted == true)
        #expect(effects == [.updateActivity])
    }

    @Test
    func unchangedActiveStatusDoesNotUpdateActivity() {
        var machine = LiveActivityMachine(
            state: .active,
            content: LiveActivityMachine.Content(
                status: "Listening",
                isMuted: false
            )
        )

        let effects = machine.transition(
            .statusUpdated(status: "Listening", isMuted: false)
        )

        #expect(effects.isEmpty)
    }

    @Test
    func endRequestEndsActivityAndNotifiesOnce() {
        var machine = LiveActivityMachine(state: .active)

        let effects = machine.transition(.endRequested)

        #expect(machine.state == .ending)
        #expect(machine.content.endRequested)
        #expect(effects == [.notifyEndRequested, .endActivity])

        let repeatedEffects = machine.transition(.endRequested)
        #expect(repeatedEffects.isEmpty)
    }

    @Test
    func statusUpdatesAreIgnoredWhileEnding() {
        var machine = LiveActivityMachine(
            state: .ending,
            content: LiveActivityMachine.Content(
                status: "Listening",
                endRequested: true
            )
        )

        let effects = machine.transition(
            .statusUpdated(status: "Speaking", isMuted: false)
        )

        #expect(machine.state == .ending)
        #expect(machine.content.status == "Listening")
        #expect(effects.isEmpty)
    }

    @Test
    func activityStartedAfterEndRequestIsEndedImmediately() {
        var machine = LiveActivityMachine(
            state: .ending,
            content: LiveActivityMachine.Content(
                status: "Listening",
                endRequested: true
            )
        )

        let effects = machine.transition(.activityStarted)

        #expect(machine.state == .ended)
        #expect(effects == [.endActivity])
    }

    @Test
    func activityEndedIsTerminal() {
        var machine = LiveActivityMachine(state: .ended)

        let statusEffects = machine.transition(
            .statusUpdated(status: "Listening", isMuted: false)
        )
        let visualEffects = machine.transition(
            .visualUpdated(
                isScreenSharing: true,
                isCameraSharing: false
            )
        )
        let endEffects = machine.transition(.endRequested)

        #expect(machine.state == .ended)
        #expect(statusEffects.isEmpty)
        #expect(visualEffects.isEmpty)
        #expect(endEffects.isEmpty)
    }

    @Test
    func visualUpdatesWhileIdleAreStoredWithoutAnActivity() {
        var machine = LiveActivityMachine()

        let effects = machine.transition(
            .visualUpdated(
                isScreenSharing: true,
                isCameraSharing: true
            )
        )

        #expect(machine.state == .idle)
        #expect(machine.content.isScreenSharing)
        #expect(machine.content.isCameraSharing)
        #expect(effects.isEmpty)
    }

    @Test
    func activityStartFailureAllowsRetry() {
        var machine = LiveActivityMachine()
        _ = machine.transition(
            .statusUpdated(status: "Listening", isMuted: false)
        )

        let failureEffects = machine.transition(.activityStartFailed)
        #expect(failureEffects.isEmpty)
        #expect(machine.state == .idle)

        let retryEffects = machine.transition(
            .statusUpdated(status: "Listening", isMuted: false)
        )
        #expect(retryEffects == [.requestActivity])
    }
}