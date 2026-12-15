package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.camera.core.Preview
import androidx.camera.view.PreviewView
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.platform.app.InstrumentationRegistry
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class VisualCaptureScreenTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun cameraPreviewFillsTheLandscapePanel() {
        var previewView: PreviewView? = null
        composeRule.setContent {
            AgentPleaseTheme {
                VisualCapturePreview(
                    state =
                        VisualCaptureMachine.State.Active(
                            VisualSource.Camera,
                            CameraFacing.Back
                        ),
                    cameraPreview = Preview.Builder().build(),
                    onAttachCameraPreview = {
                        previewView = it
                    }
                )
            }
        }
        composeRule.waitForIdle()

        val view = requireNotNull(previewView)
        var scaleType: PreviewView.ScaleType? = null
        var width = 0
        var height = 0
        InstrumentationRegistry
            .getInstrumentation()
            .runOnMainSync {
                scaleType = view.scaleType
                width = view.width
                height = view.height
            }
        assertEquals(
            PreviewView.ScaleType.FILL_CENTER,
            scaleType
        )
        assertTrue(
            "The camera preview should use a landscape panel",
            width > height
        )
    }

    @Test
    fun screenShareButtonRequestsScreenCapture() {
        var event: VisualCaptureMachine.Event? = null
        render(VisualCaptureMachine.State.Idle) {
            event = it
        }

        composeRule.onNodeWithContentDescription("Share screen")
            .performClick()

        assertEquals(
            VisualCaptureMachine.Event.ScreenShareRequested,
            event
        )
    }

    @Test
    fun cameraSwitchButtonRequestsTheOtherCamera() {
        var event: VisualCaptureMachine.Event? = null
        render(
            VisualCaptureMachine.State.Active(
                VisualSource.Camera,
                CameraFacing.Back
            )
        ) {
            event = it
        }

        composeRule.onNodeWithContentDescription("Use front camera")
            .performClick()

        assertEquals(
            VisualCaptureMachine.Event.CameraSwitchRequested,
            event
        )
    }

    @Test
    fun screenSharingShowsBackgroundNoteAndStop() {
        var event: VisualCaptureMachine.Event? = null
        render(
            VisualCaptureMachine.State.Active(
                VisualSource.Screen,
                null
            )
        ) {
            event = it
        }

        composeRule.onNodeWithText(
            "Screen sharing continues in the background."
        ).assertExists()
        composeRule.onNodeWithContentDescription("Stop screen sharing")
            .performClick()

        assertEquals(
            VisualCaptureMachine.Event.VisualStopRequested,
            event
        )
    }

    private fun render(
        visualState: VisualCaptureMachine.State,
        onVisualEvent: (VisualCaptureMachine.Event) -> Unit
    ) {
        composeRule.setContent {
            AgentPleaseTheme {
                androidx.compose.foundation.layout.Column {
                    VisualCapturePreview(
                        state = visualState,
                        cameraPreview = null,
                        onAttachCameraPreview = {}
                    )
                    VisualCaptureControls(
                        state = visualState,
                        onEvent = onVisualEvent
                    )
                }
            }
        }
    }
}