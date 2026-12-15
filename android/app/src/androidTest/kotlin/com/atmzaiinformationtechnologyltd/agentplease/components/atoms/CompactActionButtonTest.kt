package com.atmzaiinformationtechnologyltd.agentplease.components.atoms

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ScreenShare
import androidx.compose.ui.test.assertHeightIsEqualTo
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsEqualTo
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import org.junit.Rule
import org.junit.Test

class CompactActionButtonTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun compactActionKeepsAOneWordLabelAndFullAccessibleName() {
        composeRule.setContent {
            AgentPleaseTheme {
                CompactActionButton(
                    text = "Screen",
                    icon = Icons.AutoMirrored.Filled.ScreenShare,
                    accessibilityLabel = "Share screen",
                    onClick = {}
                )
            }
        }

        composeRule.onNodeWithText("Screen").assertIsDisplayed()
        composeRule
            .onNodeWithContentDescription("Share screen")
            .assertWidthIsEqualTo(84.dp)
            .assertHeightIsEqualTo(84.dp)
    }
}
