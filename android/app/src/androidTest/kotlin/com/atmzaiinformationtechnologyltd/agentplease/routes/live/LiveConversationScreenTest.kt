package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveProvider
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveRelayWebSocketTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveSessionResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.LiveRelayWebSocketTransport as GeneratedLiveRelayWebSocketTransport
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LiveConversationScreenTest {
    @get:Rule
    val composeTestRule = createComposeRule()

    @Test
    fun endedTranscriptFillsSpaceAboveActions() {
        composeTestRule.setContent {
            AgentPleaseTheme {
                LiveConversationScreen(
                    state = LiveConversationMachine.State.Ended(
                        reason = null,
                        conversation = LiveConversationMachine.State.Conversation(
                            session = LiveSessionResponse(
                                sessionId = "test-session",
                                provider = LiveProvider.vertexMinusGemini,
                                transport = LiveTransport(
                                    actualInstance = LiveRelayWebSocketTransport(
                                        type = GeneratedLiveRelayWebSocketTransport.Type
                                            .relayPeriodWebsocket,
                                        url = "wss://example.invalid/live"
                                    )
                                )
                            ),
                            transcript = listOf(
                                LiveConversationMachine.TranscriptEntry(
                                    LiveConversationMachine.TranscriptRole.User,
                                    "Hello"
                                )
                            )
                        )
                    ),
                    onEvent = {},
                    onBack = {}
                )
            }
        }

        val transcriptBounds = composeTestRule
            .onNode(hasScrollToIndexAction())
            .getBoundsInRoot()
        val actionBounds = composeTestRule
            .onNodeWithContentDescription("Start again")
            .getBoundsInRoot()
        val actionGap = actionBounds.top.value - transcriptBounds.bottom.value

        assertTrue("Expected only padding above Again; got $actionGap dp", actionGap in 0f..24f)
    }

    @Test
    fun endedActionsStayNearTheBottomForShortConversations() {
        composeTestRule.setContent {
            AgentPleaseTheme {
                LiveConversationScreen(
                    state = LiveConversationMachine.State.Ended(
                        reason = null
                    ),
                    onEvent = {},
                    onBack = {}
                )
            }
        }

        val actionBottom =
            composeTestRule
                .onNodeWithText("Again")
                .getBoundsInRoot()
                .bottom
        val rootBottom =
            composeTestRule
                .onRoot()
                .getBoundsInRoot()
                .bottom

        assertTrue(
            "Again should be near the bottom, but was at $actionBottom in $rootBottom",
            actionBottom.value > rootBottom.value - 120f
        )
    }
}