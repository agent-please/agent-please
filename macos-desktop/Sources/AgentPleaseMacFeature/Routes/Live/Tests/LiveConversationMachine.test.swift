import Foundation
import Testing

@testable import AgentPleaseMacFeature

private func pending() -> LiveConversationMachine.PendingConversation {
    LiveConversationMachine.PendingConversation(
        runID: "run-1",
        conversationID: "conversation-1",
        userID: "user-1",
        context: nil,
        startedAt: 1_000
    )
}

private func session() -> LiveConversationMachine.LiveSession {
    LiveConversationMachine.LiveSession(
        sessionID: "session-1",
        provider: "vertex-gemini",
        transport: .relayWebSocket(
            URL(string: "wss://relay.example.test")!
        )
    )
}

private func context() -> LiveConversationMachine.LiveContext {
    LiveConversationMachine.LiveContext(
        pending: pending(),
        session: session()
    )
}

@Test
func liveSessionStartsAndConnectsThroughTheRelay() {
    let requesting = LiveConversationMachine.transition(
        from: .idle,
        on: .startPrepared(pending())
    )
    #expect(requesting.state == .requestingPermission(pending()))
    #expect(requesting.effects == [.requestPermission(runID: "run-1")])

    let creating = LiveConversationMachine.transition(
        from: requesting.state,
        on: .permissionCompleted(runID: "run-1", .success(()))
    )
    #expect(creating.state == .creatingSession(pending()))

    let connecting = LiveConversationMachine.transition(
        from: creating.state,
        on: .sessionCreated(runID: "run-1", .success(session()))
    )
    #expect(connecting.state == .connecting(context()))

    let listening = LiveConversationMachine.transition(
        from: connecting.state,
        on: .transportOpened(runID: "run-1")
    )
    #expect(listening.state == .listening(context()))
    #expect(listening.effects == [.startAudio(runID: "run-1")])
}

@Test
func liveMuteDropsCapturedAudio() {
    let listening = LiveConversationMachine.State.listening(context())
    let unmuted = LiveConversationMachine.transition(
        from: listening,
        on: .audioCaptured(runID: "run-1", Data([1, 2]))
    )
    #expect(unmuted.effects == [.sendAudio(Data([1, 2]))])

    let muted = LiveConversationMachine.transition(
        from: listening,
        on: .muteToggled
    )
    let dropped = LiveConversationMachine.transition(
        from: muted.state,
        on: .audioCaptured(runID: "run-1", Data([1, 2]))
    )
    #expect(dropped.effects.isEmpty)
}

@Test
func liveRelayAudioTranscriptAndEndDriveState() {
    let listening = LiveConversationMachine.State.listening(context())
    let audio = LiveConversationMachine.transition(
        from: listening,
        on: .relayFrame(
            runID: "run-1",
            Data(#"{"type":"audio","audio":"AQID"}"#.utf8)
        )
    )
    #expect(audio.state == .speaking(context()))
    #expect(audio.effects == [.playAudio(Data([1, 2, 3]))])

    let transcript = LiveConversationMachine.transition(
        from: listening,
        on: .relayFrame(
            runID: "run-1",
            Data(
                #"{"type":"transcript","role":"assistant","text":"Hi there"}"#
                    .utf8
            )
        )
    )
    guard case let .speaking(context) = transcript.state else {
        Issue.record("Expected the assistant speaking state")
        return
    }
    #expect(context.transcript.count == 1)

    let ended = LiveConversationMachine.transition(
        from: transcript.state,
        on: .endRequested
    )
    #expect(ended.effects.contains { effect in
        if case .saveConversation = effect { return true }
        return false
    })
}

@Test
func liveComputerUseToolCallRunsAndReturnsResult() {
    let listening = LiveConversationMachine.State.listening(context())
    let toolCall = LiveConversationMachine.transition(
        from: listening,
        on: .relayFrame(
            runID: "run-1",
            Data(
                #"{"type":"tool_call","name":"computer_use","callId":"call-1","arguments":{"goal":"open Safari"}}"#
                    .utf8
            )
        )
    )
    #expect(toolCall.state == .thinking(context()))
    #expect(
        toolCall.effects == [
            .runComputerUse(
                runID: "run-1",
                callID: "call-1",
                goal: "open Safari",
                inputs: [:]
            )
        ]
    )

    let withInputs = LiveConversationMachine.transition(
        from: listening,
        on: .relayFrame(
            runID: "run-1",
            Data(
                #"{"type":"tool_call","name":"computer_use","callId":"call-2","arguments":{"goal":"search","inputs":{"query":"swift"}}}"#
                    .utf8
            )
        )
    )
    #expect(
        withInputs.effects == [
            .runComputerUse(
                runID: "run-1",
                callID: "call-2",
                goal: "search",
                inputs: ["query": "swift"]
            )
        ]
    )

    let completed = LiveConversationMachine.transition(
        from: toolCall.state,
        on: .computerUseCompleted(
            runID: "run-1",
            callID: "call-1",
            .success("Opened Safari")
        )
    )
    guard case let .sendToolResponse(name, callID, response) =
        completed.effects.first
    else {
        Issue.record("Expected a tool response")
        return
    }
    #expect(name == "computer_use")
    #expect(callID == "call-1")
    #expect(response.contains("Opened Safari"))
}

@Test
func liveComputerUseConfirmationPausesAndResumes() {
    let listening = LiveConversationMachine.State.listening(context())
    let toolCall = LiveConversationMachine.transition(
        from: listening,
        on: .relayFrame(
            runID: "run-1",
            Data(
                #"{"type":"tool_call","name":"computer_use","callId":"call-1","arguments":{"goal":"send the email"}}"#
                    .utf8
            )
        )
    )
    let confirmation = LiveConversationMachine.PendingComputerUse(
        id: "confirmation-1",
        callID: "call-1",
        goal: "send the email",
        risk: .send
    )
    let requested = LiveConversationMachine.transition(
        from: toolCall.state,
        on: .computerUseConfirmationRequested(
            runID: "run-1",
            confirmation: confirmation
        )
    )
    guard case let .thinking(requestedContext) = requested.state else {
        Issue.record("Expected the live session to wait for confirmation")
        return
    }
    #expect(requestedContext.computerUseConfirmation == confirmation)

    let resolved = LiveConversationMachine.transition(
        from: requested.state,
        on: .computerUseConfirmationResolved(
            runID: "run-1",
            confirmationID: "confirmation-1",
            approved: true
        )
    )
    guard case let .thinking(resolvedContext) = resolved.state else {
        Issue.record("Expected the live session to resume")
        return
    }
    #expect(resolvedContext.computerUseConfirmation == nil)

    let completed = LiveConversationMachine.transition(
        from: requested.state,
        on: .computerUseCompleted(
            runID: "run-1",
            callID: "call-1",
            .failure(DesktopFeatureError("The send action was not approved."))
        )
    )
    guard case let .thinking(completedContext) = completed.state else {
        Issue.record("Expected completion to clear confirmation")
        return
    }
    #expect(completedContext.computerUseConfirmation == nil)
}

@Test
func liveComputerUseRejectsAnEmptyGoal() {
    let listening = LiveConversationMachine.State.listening(context())
    let toolCall = LiveConversationMachine.transition(
        from: listening,
        on: .relayFrame(
            runID: "run-1",
            Data(
                #"{"type":"tool_call","name":"computer_use","callId":"call-1","arguments":{}}"#
                    .utf8
            )
        )
    )
    guard case let .sendToolResponse(name, _, response) =
        toolCall.effects.first
    else {
        Issue.record("Expected an error tool response")
        return
    }
    #expect(name == "computer_use")
    #expect(response.contains("requires a non-empty goal"))
}

@Test
func liveVisualFramesOnlySendWhileActive() {
    let listening = LiveConversationMachine.State.listening(context())
    let starting = LiveConversationMachine.transition(
        from: listening,
        on: .visualStartRequested(.screen)
    )
    guard case let .listening(context) = starting.state else {
        Issue.record("Expected visual startup")
        return
    }
    #expect(context.visual == .starting(.screen))

    let active = LiveConversationMachine.transition(
        from: starting.state,
        on: .visualCaptureStarted(
            runID: "run-1",
            .screen,
            .success(
                LiveConversationMachine.VisualCaptureHandle(
                    kind: .screen,
                    stop: {}
                )
            )
        )
    )
    let sending = LiveConversationMachine.transition(
        from: active.state,
        on: .visualFrameCaptured(
            runID: "run-1",
            Data([1]),
            mimeType: "image/jpeg"
        )
    )
    #expect(
        sending.effects == [
            .sendVideo(Data([1]), mimeType: "image/jpeg")
        ]
    )
}
