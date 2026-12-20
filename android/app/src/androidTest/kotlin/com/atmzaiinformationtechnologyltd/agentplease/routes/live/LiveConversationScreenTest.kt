package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LiveConversationScreenTest {
    @get:Rule
    val composeTestRule = createComposeRule()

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