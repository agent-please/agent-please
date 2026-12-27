package com.atmzaiinformationtechnologyltd.agentplease.routes.settings

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.PasskeyUser
import org.junit.Rule
import org.junit.Test

class AccountSettingsScreenTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun sectionTabsShowOnlyTheSelectedSection() {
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

        composeRule.onNodeWithText("WebAuthn account metadata").assertIsDisplayed()
        composeRule.onNodeWithText("Conversation storage").assertDoesNotExist()

        composeRule.onNodeWithText("Files").performClick()
        composeRule.onNodeWithText("Conversation storage").assertIsDisplayed()
        composeRule.onNodeWithText("WebAuthn account metadata").assertDoesNotExist()

        composeRule.onNodeWithText("Danger").assertIsDisplayed()
        composeRule.onNodeWithText("Danger").performClick()
        composeRule.waitUntil(timeoutMillis = 5_000) {
            composeRule
                .onAllNodesWithText("Danger zone")
                .fetchSemanticsNodes()
                .isNotEmpty()
        }
        composeRule.onNodeWithText("Danger zone").assertIsDisplayed()
        composeRule
            .onNodeWithText("This cannot be undone.", substring = true)
            .assertExists()
        composeRule.onNodeWithText("Conversation storage").assertDoesNotExist()
    }
}
