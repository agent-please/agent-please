package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FeedbackMachineTest {
    private val toolCall =
        FeedbackMachine.ToolCall(
            name = "submit_feedback",
            callId = "call-1",
            contentId = "content-1",
            kind = FeedbackKind.Bug,
            title = "Camera preview is sideways",
            description = "Switching cameras rotates the preview."
        )

    @Test
    fun openedVoiceFeedbackStartsEditing() {
        val transition =
            FeedbackMachine.transition(
                FeedbackMachine.Snapshot(),
                FeedbackMachine.Event.Opened(
                    kind = toolCall.kind,
                    title = toolCall.title,
                    description = toolCall.description,
                    toolCall = toolCall
                )
            )

        assertEquals(
            FeedbackMachine.State.Editing,
            transition.snapshot.state
        )
        assertEquals(
            toolCall,
            transition.snapshot.toolCall
        )
        assertEquals(
            FeedbackKind.Bug,
            transition.snapshot.kind
        )
        assertEquals(
            toolCall.title,
            transition.snapshot.title
        )
    }

    @Test
    fun kindSelectionUpdatesTheDraft() {
        val transition =
            FeedbackMachine.transition(
                FeedbackMachine.Snapshot(
                    state = FeedbackMachine.State.Editing
                ),
                FeedbackMachine.Event.KindChanged(
                    FeedbackKind.Feature
                )
            )

        assertEquals(
            FeedbackKind.Feature,
            transition.snapshot.kind
        )
    }

    @Test
    fun validSubmitStartsSubmission() {
        val transition =
            FeedbackMachine.transition(
                FeedbackMachine.Snapshot(
                    state = FeedbackMachine.State.Editing,
                    kind = FeedbackKind.Feature,
                    title = "Feature title",
                    description = "Feature description",
                    toolCall = toolCall
                ),
                FeedbackMachine.Event.SubmitRequested
            )

        assertEquals(
            FeedbackMachine.State.Submitting,
            transition.snapshot.state
        )
        assertEquals(
            FeedbackMachine.Effect.Submit,
            transition.effect
        )
    }

    @Test
    fun emptyTitleFailsWithoutSubmitting() {
        val transition =
            FeedbackMachine.transition(
                FeedbackMachine.Snapshot(
                    state = FeedbackMachine.State.Editing,
                    title = "  ",
                    description = "Feedback description"
                ),
                FeedbackMachine.Event.SubmitRequested
            )

        assertTrue(
            transition.snapshot.state
                is FeedbackMachine.State.Failed
        )
        assertNull(transition.effect)
    }

    @Test
    fun submittedVoiceFeedbackResolvesTheToolCall() {
        val transition =
            FeedbackMachine.transition(
                FeedbackMachine.Snapshot(
                    state = FeedbackMachine.State.Submitting,
                    kind = FeedbackKind.Feature,
                    title = "Feature title",
                    description = "Feature description",
                    toolCall = toolCall
                ),
                FeedbackMachine.Event.SubmitSucceeded(
                    issueUrl = "https://example.test/issues/42",
                    issueNumber = 42,
                    kind = FeedbackKind.Feature,
                    supportId = "support-42"
                )
            )

        assertEquals(
            FeedbackMachine.State.Submitted(
                issueUrl = "https://example.test/issues/42",
                issueNumber = 42,
                kind = FeedbackKind.Feature,
                supportId = "support-42"
            ),
            transition.snapshot.state
        )
        assertEquals(
            FeedbackMachine.Effect.Resolve(
                toolCall,
                FeedbackMachine.Resolution.Submitted(
                    issueUrl = "https://example.test/issues/42",
                    issueNumber = 42,
                    kind = FeedbackKind.Feature,
                    supportId = "support-42"
                )
            ),
            transition.effect
        )
    }

    @Test
    fun cancelResolvesTheToolCall() {
        val transition =
            FeedbackMachine.transition(
                FeedbackMachine.Snapshot(
                    state = FeedbackMachine.State.Editing,
                    toolCall = toolCall
                ),
                FeedbackMachine.Event.CancelRequested
            )

        assertEquals(
            FeedbackMachine.State.Closed,
            transition.snapshot.state
        )
        assertEquals(
            FeedbackMachine.Effect.Resolve(
                toolCall,
                FeedbackMachine.Resolution.Cancelled
            ),
            transition.effect
        )
    }

    @Test
    fun feedbackKindUsesWireValuesAndLabels() {
        assertEquals(
            FeedbackKind.Bug,
            FeedbackKind.fromWireValue("bug")
        )
        assertEquals(
            "Bug report",
            FeedbackKind.Bug.label
        )
        assertEquals(
            "Feature request",
            FeedbackKind.Feature.label
        )
        assertEquals(
            "General feedback",
            FeedbackKind.Feedback.label
        )
        assertEquals(
            FeedbackKind.Feedback,
            FeedbackKind.fromWireValue("unknown")
        )
    }
}