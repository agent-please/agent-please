package com.atmzaiinformationtechnologyltd.agentplease.routes.billing

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Rule
import org.junit.Test

class BillingScreenTest {
    @get:Rule
    val composeRule = createComposeRule()

    private val wallet = BillingMachine.Wallet(
        availableCredits = 250,
        starterCredits = 100,
        starterGrantedAt = 1_000,
        updatedAt = 2_000
    )

    private val products = listOf(
        BillingMachine.Product("credits_100", 100, "$1.00"),
        BillingMachine.Product("credits_500", 500, "$5.00")
    )

    @Test
    fun balanceAndProductsAreVisible() {
        val machine = BillingMachine(
            initialState = BillingMachine.State.Ready(wallet, products),
            actors = BillingMachine.Actors(
                load = { wallet to products },
                purchase = { BillingMachine.PurchaseOutcome.Cancelled },
                restore = { wallet }
            ),
            scope = CoroutineScope(Dispatchers.Main)
        )

        composeRule.setContent {
            AgentPleaseTheme {
                BillingScreen(machine = machine, onBack = {})
            }
        }

        composeRule.onNodeWithText("250").assertIsDisplayed()
        composeRule.onNodeWithText("credits available").assertIsDisplayed()
        composeRule.onNodeWithText("$5.00").assertIsDisplayed()
        composeRule.onNodeWithText("500 credits").performClick()
        composeRule.onNodeWithText("Restore purchases").assertIsDisplayed()
    }
}