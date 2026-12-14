import Testing
@testable import AgentPleaseFeature

@MainActor
struct BugReportMachineTests {
    private let toolCall = BugReportMachine.ToolCall(
        name: "report_bug",
        callId: "call-1",
        contentId: "content-1",
        title: "Camera preview is sideways",
        description: "Switching cameras rotates the preview."
    )

    @Test
    func openedVoiceReportStartsEditing() {
        let transition = BugReportMachine.transition(
            from: BugReportMachine.Snapshot(),
            on: .opened(
                title: toolCall.title,
                description: toolCall.description,
                toolCall: toolCall
            )
        )

        #expect(transition.snapshot.state == .editing)
        #expect(transition.snapshot.toolCall == toolCall)
        #expect(transition.snapshot.title == toolCall.title)
    }

    @Test
    func validSubmitStartsSubmission() {
        let transition = BugReportMachine.transition(
            from: BugReportMachine.Snapshot(
                state: .editing,
                title: "Bug title",
                description: "Bug description",
                toolCall: toolCall
            ),
            on: .submitRequested
        )

        #expect(transition.snapshot.state == .submitting)
        #expect(transition.effect == .submit)
    }

    @Test
    func emptyTitleFailsWithoutSubmitting() {
        let transition = BugReportMachine.transition(
            from: BugReportMachine.Snapshot(
                state: .editing,
                title: "  ",
                description: "Bug description"
            ),
            on: .submitRequested
        )

        #expect(transition.snapshot.state == .failed(
            message: "Add a short title for the bug."
        ))
        #expect(transition.effect == nil)
    }

    @Test
    func submittedVoiceReportResolvesTheToolCall() {
        let transition = BugReportMachine.transition(
            from: BugReportMachine.Snapshot(
                state: .submitting,
                title: "Bug title",
                description: "Bug description",
                toolCall: toolCall
            ),
            on: .submitSucceeded(
                issueUrl: "https://example.test/issues/42",
                issueNumber: 42
            )
        )

        #expect(transition.effect == .resolve(
            toolCall,
            .submitted(
                issueUrl: "https://example.test/issues/42",
                issueNumber: 42
            )
        ))
    }

    @Test
    func cancelResolvesTheToolCall() {
        let transition = BugReportMachine.transition(
            from: BugReportMachine.Snapshot(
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