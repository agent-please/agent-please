package com.atmzaiinformationtechnologyltd.agentplease.routes.billing

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class BillingMachineTest {
    private val wallet = BillingMachine.Wallet(
        availableCredits = 100,
        starterCredits = 100,
        starterGrantedAt = 1_000,
        updatedAt = 1_000
    )

    private val products = listOf(
        BillingMachine.Product("credits_100", 100, "$1.00"),
        BillingMachine.Product("credits_500", 500, "$5.00")
    )

    private val purchase = BillingMachine.Purchase(
        id = "purchase-id",
        store = "google",
        productId = "credits_500",
        credits = 500,
        amountCents = 500,
        currency = "USD",
        status = "completed",
        purchasedAt = 2_000,
        refundedAt = null
    )

    private fun actors() = BillingMachine.Actors(
        load = { wallet to products },
        purchase = { BillingMachine.PurchaseOutcome.Cancelled },
        restore = { wallet }
    )

    @Test
    fun startsByLoadingWalletAndProducts() {
        val transition = BillingMachine.transition(
            BillingMachine.State.Idle,
            BillingMachine.Event.Appeared
        )

        assertEquals(BillingMachine.State.Loading, transition.state)
        assertEquals(BillingMachine.Effect.Load, transition.effect)
    }

    @Test
    fun refreshesWhenReadyScreenAppears() {
        val transition = BillingMachine.transition(
            BillingMachine.State.Ready(wallet, products),
            BillingMachine.Event.Appeared
        )

        assertEquals(BillingMachine.State.Loading, transition.state)
        assertEquals(BillingMachine.Effect.Load, transition.effect)
    }

    @Test
    fun loadsIntoReadyState() {
        val transition = BillingMachine.transition(
            BillingMachine.State.Loading,
            BillingMachine.Event.LoadCompleted(wallet, products)
        )

        assertEquals(
            BillingMachine.State.Ready(wallet, products),
            transition.state
        )
    }

    @Test
    fun purchaseTransitionsThroughStoreConfirmation() {
        val requested = BillingMachine.transition(
            BillingMachine.State.Ready(wallet, products),
            BillingMachine.Event.PurchaseRequested("credits_500")
        )
        assertEquals(
            BillingMachine.State.Purchasing(
                wallet,
                products,
                "credits_500"
            ),
            requested.state
        )
        assertEquals(
            BillingMachine.Effect.Purchase("credits_500"),
            requested.effect
        )

        val updatedWallet = wallet.copy(availableCredits = 600)
        val completed = BillingMachine.transition(
            requested.state,
            BillingMachine.Event.PurchaseCompleted(purchase, updatedWallet)
        )
        assertEquals(
            BillingMachine.State.Ready(updatedWallet, products),
            completed.state
        )
    }

    @Test
    fun purchaseCancellationAndPendingStates() {
        val purchasing = BillingMachine.State.Purchasing(
            wallet,
            products,
            "credits_500"
        )

        assertEquals(
            BillingMachine.State.Ready(wallet, products),
            BillingMachine.transition(
                purchasing,
                BillingMachine.Event.PurchaseCancelled
            ).state
        )
        assertEquals(
            BillingMachine.State.Pending(
                wallet,
                products,
                "credits_500"
            ),
            BillingMachine.transition(
                purchasing,
                BillingMachine.Event.PurchasePending("credits_500")
            ).state
        )
        assertEquals(
            BillingMachine.State.Ready(wallet, products),
            BillingMachine.transition(
                BillingMachine.State.Pending(
                    wallet,
                    products,
                    "credits_500"
                ),
                BillingMachine.Event.Dismissed
            ).state
        )
    }

    @Test
    fun restoreTransitions() {
        val restoring = BillingMachine.transition(
            BillingMachine.State.Ready(wallet, products),
            BillingMachine.Event.RestoreRequested
        )
        assertEquals(
            BillingMachine.State.Restoring(wallet, products),
            restoring.state
        )
        assertEquals(BillingMachine.Effect.Restore, restoring.effect)

        val restored = BillingMachine.transition(
            restoring.state,
            BillingMachine.Event.RestoreCompleted(wallet)
        )
        assertEquals(
            BillingMachine.State.Ready(wallet, products),
            restored.state
        )
    }

    @Test
    fun failuresCanBeDismissedAndRetried() {
        val failed = BillingMachine.State.Failed(
            wallet,
            products,
            "The store is unavailable."
        )

        assertEquals(
            BillingMachine.State.Ready(wallet, products),
            BillingMachine.transition(
                failed,
                BillingMachine.Event.Dismissed
            ).state
        )
        assertEquals(
            BillingMachine.Effect.Load,
            BillingMachine.transition(
                failed,
                BillingMachine.Event.Appeared
            ).effect
        )
    }

    @Test
    fun machineRunsLoadActor() = runTest(UnconfinedTestDispatcher()) {
        val machine = BillingMachine(
            actors = actors(),
            scope = backgroundScope
        )

        machine.send(BillingMachine.Event.Appeared)

        assertEquals(
            BillingMachine.State.Ready(wallet, products),
            machine.state.value
        )
    }
}