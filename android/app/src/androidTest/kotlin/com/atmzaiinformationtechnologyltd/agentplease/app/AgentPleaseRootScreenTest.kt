package com.atmzaiinformationtechnologyltd.agentplease.app

import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertHeightIsEqualTo
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsEqualTo
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.routes.auth.AuthMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.billing.BillingMachine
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
    fun signedInHomeShowsCompactActionsNearTheTop() {
        var density = Density(1f)
        var startedConversation = false
        composeRule.mainClock.autoAdvance = false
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
                    onStartLiveConversation = { startedConversation = true },
                    onOpenSettings = {},
                    onSignedOut = {},
                    previewBillingState = BillingMachine.State.Loading,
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

        val greetingTop =
            composeRule
                .onNodeWithText("Welcome, Agent Please user")
                .fetchSemanticsNode().boundsInRoot.top
        val screenHeight =
            composeRule.onRoot().fetchSemanticsNode().boundsInRoot.height
        assertTrue(
            "The greeting should be in the upper half without a full-height toolbar",
            greetingTop < screenHeight / 2
        )
        composeRule.onNodeWithText("Talk").assertIsDisplayed()
        composeRule.onNodeWithText("See all").assertIsDisplayed()
        for (label in listOf("Start live conversation", "Link a device", "Account settings")) {
            composeRule.onNodeWithContentDescription(label)
                .assertWidthIsEqualTo(84.dp)
                .assertHeightIsEqualTo(84.dp)
        }
        composeRule.onNodeWithContentDescription("Start live conversation").performClick()
        composeRule.runOnIdle { assertTrue(startedConversation) }
    }
}