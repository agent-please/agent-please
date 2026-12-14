package com.atmzaiinformationtechnologyltd.agentplease.app

import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.routes.auth.AuthMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.home.HomeMachine
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.PasskeyUser
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransitionTransportMachine
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class AgentPleaseRootScreenTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun signedInTopBarDoesNotApplyStatusBarInsetTwice() {
        var density = Density(1f)
        composeRule.setContent {
            density = LocalDensity.current
            AgentPleaseTheme {
                AgentPleaseRootScreen(
                    authState = AuthMachine.State.Idle,
                    transportActors =
                        TransitionTransportMachine.Actors {
                            error(
                                "Transport is not available in tests."
                            )
                        },
                    onAuthEvent = {},
                    onLinkDevice = {},
                    onStartLiveConversation = {},
                    onOpenSettings = {},
                    onSignedOut = {},
                    previewHomeState =
                        HomeMachine.State.SignedIn(
                            PasskeyUser(
                                id = "preview-user",
                                name = "user-preview-user",
                                displayName =
                                    "Agent Please user"
                            )
                        )
                )
            }
        }
        composeRule.waitForIdle()

        val topBarTitleTop =
            composeRule
                .onAllNodesWithText("Agent Please")
                .fetchSemanticsNodes()
                .minOf { it.boundsInRoot.top }
        val maximumTitleTop =
            with(density) { 100.dp.toPx() }
        assertTrue(
            "The top app bar should consume the status-bar inset once",
            topBarTitleTop < maximumTitleTop
        )
    }
}