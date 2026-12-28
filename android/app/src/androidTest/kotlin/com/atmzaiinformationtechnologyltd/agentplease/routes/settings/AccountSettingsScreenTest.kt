package com.atmzaiinformationtechnologyltd.agentplease.routes.settings

import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.PasskeyUser
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class AccountSettingsScreenTest {
    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    @Test
    fun categoryRowsOpenDetailsAndBothBackControlsReturnToOverview() {
        composeRule.runOnUiThread { composeRule.activity.enableEdgeToEdge() }
        composeRule.setContent {
            AgentPleaseTheme {
                AccountSettingsScreen(
                    state = AccountSettingsMachine.State.Editing(
                        PasskeyUser(
                            id = "preview-user",
                            name = "user-preview-user",
                            displayName = "Agent Please user"
                        ),
                        null
                    ),
                    onEvent = {},
                    onBack = {}
                )
            }
        }

        val minimumTitleTop = composeRule.runOnIdle {
            val decor = composeRule.activity.window.decorView
            val statusBarTop = requireNotNull(ViewCompat.getRootWindowInsets(decor))
                .getInsets(WindowInsetsCompat.Type.statusBars()).top
            assertTrue("The fixture must have a visible status bar", statusBarTop > 0)
            statusBarTop + 24 * decor.resources.displayMetrics.density - 1
        }
        val heading = SemanticsMatcher.keyIsDefined(SemanticsProperties.Heading)
        assertTrue(
            "The overview title should start below the status bar and screen padding",
            composeRule.onNode(heading and hasText("Settings"))
                .fetchSemanticsNode().boundsInWindow.top >= minimumTitleTop
        )
        composeRule.onNodeWithText("Account").assertIsDisplayed()
        composeRule.onNodeWithText("Danger zone").assertIsDisplayed()
        composeRule.onNodeWithText("WebAuthn account metadata").assertDoesNotExist()
        composeRule.onNodeWithText("Conversation storage").assertDoesNotExist()

        composeRule.onNodeWithText("Conversations and files").performClick()
        assertTrue(
            "The detail title should start below the status bar and screen padding",
            composeRule.onNode(heading and hasText("Conversations and files"))
                .fetchSemanticsNode().boundsInWindow.top >= minimumTitleTop
        )
        composeRule.onNodeWithText("Conversation storage").assertIsDisplayed()
        composeRule.onNodeWithText("Danger zone").assertDoesNotExist()

        composeRule.onNodeWithContentDescription("Back to Settings").performClick()
        composeRule.onNodeWithText("Danger zone").performClick()
        composeRule
            .onNodeWithText("This cannot be undone.", substring = true)
            .assertExists()
        composeRule.onNodeWithText("Conversation storage").assertDoesNotExist()
        UiDevice.getInstance(InstrumentationRegistry.getInstrumentation()).pressBack()
        composeRule.onNodeWithText("Account").assertIsDisplayed()
        composeRule.onNodeWithText("This cannot be undone.", substring = true).assertDoesNotExist()
    }
}
