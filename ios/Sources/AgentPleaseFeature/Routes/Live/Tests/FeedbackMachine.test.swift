import Testing
@testable import AgentPleaseFeature

@MainActor
struct FeedbackMachineTests {
    private let toolCall = FeedbackMachine.ToolCall(
        name: "submit_feedback",
        callId: "call-1",
        contentId: "content-1",
        kind: .bug,
        title: "Camera preview is sideways",
        description: "Switching cameras rotates the preview."
    )

    @Test
    func feedbackKindsHaveDisplayLabels() {
        #expect(FeedbackKind.bug.displayName == "Bug report")
        #expect(FeedbackKind.feature.displayName == "Feature request")
        #expect(FeedbackKind.feedback.displayName == "General feedback")
    }

    @Test
    func openedVoiceFeedbackStartsEditing() {
        let transition = FeedbackMachine.transition(
            from: FeedbackMachine.Snapshot(),
            on: .opened(
                kind: toolCall.kind,
                title: toolCall.title,
                description: toolCall.description,
                toolCall: toolCall
            )
        )

        #expect(transition.snapshot.state == .editing)
        #expect(transition.snapshot.kind == .bug)
        #expect(transition.snapshot.toolCall == toolCall)
        #expect(transition.snapshot.title == toolCall.title)
    }

    @Test
    func kindCanBeChangedBeforeSubmitting() {
        let transition = FeedbackMachine.transition(
            from: FeedbackMachine.Snapshot(state: .editing),
            on: .kindChanged(.feature)
        )

        #expect(transition.snapshot.state == .editing)
        #expect(transition.snapshot.kind == .feature)
    }

    @Test
    func validSubmitStartsSubmission() {
        let transition = FeedbackMachine.transition(
            from: FeedbackMachine.Snapshot(
                state: .editing,
                title: "Bug title",
                description: "Bug description",
                kind: .bug,
                toolCall: toolCall
            ),
            on: .submitRequested
        )

        #expect(transition.snapshot.state == .submitting)
        #expect(transition.effect == .submit)
    }

    @Test
    func emptyTitleFailsWithoutSubmitting() {
        let transition = FeedbackMachine.transition(
            from: FeedbackMachine.Snapshot(
                state: .editing,
                title: "  ",
                description: "Bug description"
            ),
            on: .submitRequested
        )

        #expect(transition.snapshot.state == .failed(
            message: "Add a short title for your feedback."
        ))
        #expect(transition.effect == nil)
    }

    @Test
    func submittedVoiceFeedbackResolvesTheToolCall() {
        let transition = FeedbackMachine.transition(
            from: FeedbackMachine.Snapshot(
                state: .submitting,
                title: "Bug title",
                description: "Bug description",
                kind: .bug,
                toolCall: toolCall
            ),
            on: .submitSucceeded(
                issueUrl: "https://example.test/issues/42",
                issueNumber: 42,
                kind: .bug,
                supportId: "support-42"
            )
        )

        #expect(transition.snapshot.state == .submitted(
            issueUrl: "https://example.test/issues/42",
            issueNumber: 42,
            kind: .bug,
            supportId: "support-42"
        ))
        #expect(transition.effect == .resolve(
            toolCall,
            .submitted(
                issueUrl: "https://example.test/issues/42",
                issueNumber: 42,
                kind: .bug,
                supportId: "support-42"
            )
        ))
    }

    @Test
    func cancelResolvesTheToolCall() {
        let transition = FeedbackMachine.transition(
            from: FeedbackMachine.Snapshot(
                state: .editing,
                toolCall: toolCall
            ),
            on: .cancelRequested
        )

        #expect(transition.snapshot.state == .closed)
        #expect(transition.effect == .resolve(
            toolCall,
            .cancelled
        ))
    }
}