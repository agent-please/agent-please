package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BugReportMachineTest {
    private val toolCall =
        BugReportMachine.ToolCall(
            name = "report_bug",
            callId = "call-1",
            contentId = "content-1",
            title = "Camera preview is sideways",
            description = "Switching cameras rotates the preview."
        )

    @Test
    fun openedVoiceReportStartsEditing() {
        val transition =
            BugReportMachine.transition(
                BugReportMachine.Snapshot(),
                BugReportMachine.Event.Opened(
                    title = toolCall.title,
                    description = toolCall.description,
                    toolCall = toolCall
                )
            )

        assertEquals(
            BugReportMachine.State.Editing,
            transition.snapshot.state
        )
        assertEquals(
            toolCall,
            transition.snapshot.toolCall
        )
        assertEquals(
            toolCall.title,
            transition.snapshot.title
        )
    }

    @Test
    fun validSubmitStartsSubmission() {
        val transition =
            BugReportMachine.transition(
                BugReportMachine.Snapshot(
                    state = BugReportMachine.State.Editing,
                    title = "Bug title",
                    description = "Bug description",
                    toolCall = toolCall
                ),
                BugReportMachine.Event.SubmitRequested
            )

        assertEquals(
            BugReportMachine.State.Submitting,
            transition.snapshot.state
        )
        assertEquals(
            BugReportMachine.Effect.Submit,
            transition.effect
        )
    }

    @Test
    fun emptyTitleFailsWithoutSubmitting() {
        val transition =
            BugReportMachine.transition(
                BugReportMachine.Snapshot(
                    state = BugReportMachine.State.Editing,
                    title = "  ",
                    description = "Bug description"
                ),
                BugReportMachine.Event.SubmitRequested
            )

        assertTrue(
            transition.snapshot.state
                is BugReportMachine.State.Failed
        )
        assertNull(transition.effect)
    }

    @Test
    fun submittedVoiceReportResolvesTheToolCall() {
        val transition =
            BugReportMachine.transition(
                BugReportMachine.Snapshot(
                    state = BugReportMachine.State.Submitting,
                    title = "Bug title",
                    description = "Bug description",
                    toolCall = toolCall
                ),
                BugReportMachine.Event.SubmitSucceeded(
                    issueUrl = "https://example.test/issues/42",
                    issueNumber = 42
                )
            )

        assertEquals(
            BugReportMachine.Effect.Resolve(
                toolCall,
                BugReportMachine.Resolution.Submitted(
                    issueUrl = "https://example.test/issues/42",
                    issueNumber = 42
                )
            ),
            transition.effect
        )
    }

    @Test
    fun cancelResolvesTheToolCall() {
        val transition =
            BugReportMachine.transition(
                BugReportMachine.Snapshot(
                    state = BugReportMachine.State.Editing,
                    toolCall = toolCall
                ),
                BugReportMachine.Event.CancelRequested
            )

        assertEquals(
            BugReportMachine.State.Closed,
            transition.snapshot.state
        )
        assertEquals(
            BugReportMachine.Effect.Resolve(
                toolCall,
                BugReportMachine.Resolution.Cancelled
            ),
            transition.effect
        )
    }
}