import Foundation
import Testing
@testable import AgentPleaseFeature

@MainActor
struct BillingMachineTests {
    private let wallet = BillingMachine.Wallet(
        availableCredits: 100,
        starterCredits: 100,
        starterGrantedAt: 1_000,
        updatedAt: 1_000
    )

    private let products = [
        BillingMachine.Product(
            id: "credits_100",
            credits: 100,
            displayPrice: "$1.00"
        ),
        BillingMachine.Product(
            id: "credits_500",
            credits: 500,
            displayPrice: "$5.00"
        )
    ]

    private let purchase = BillingMachine.Purchase(
        id: "purchase-id",
        store: "apple",
        productId: "credits_500",
        credits: 500,
        amountCents: 500,
        currency: "USD",
        status: "completed",
        purchasedAt: 2_000,
        refundedAt: nil
    )

    private var actors: BillingMachine.Actors {
        BillingMachine.Actors(
            load: { (self.wallet, self.products) },
            purchase: { _ in .cancelled },
            restore: { self.wallet }
        )
    }

    @Test
    func startsByLoadingWalletAndProducts() {
        let transition = BillingMachine.transition(from: .idle, on: .appeared)

        #expect(transition.state == .loading)
        #expect(transition.effect == .load)
    }

    @Test
    func refreshesWhenReadyScreenAppears() {
        let transition = BillingMachine.transition(
            from: .ready(wallet, products),
            on: .appeared
        )

        #expect(transition.state == .loading)
        #expect(transition.effect == .load)
    }

    @Test
    func loadsIntoReadyState() {
        let transition = BillingMachine.transition(
            from: .loading,
            on: .loadCompleted(wallet, products)
        )

        #expect(transition.state == .ready(wallet, products))
        #expect(transition.effect == nil)
    }

    @Test
    func purchaseTransitionsThroughStoreConfirmation() {
        let requested = BillingMachine.transition(
            from: .ready(wallet, products),
            on: .purchaseRequested("credits_500")
        )
        #expect(
            requested.state == .purchasing(wallet, products, "credits_500")
        )
        #expect(requested.effect == .purchase("credits_500"))

        let updatedWallet = BillingMachine.Wallet(
            availableCredits: 600,
            starterCredits: 100,
            starterGrantedAt: 1_000,
            updatedAt: 3_000
        )
        let completed = BillingMachine.transition(
            from: requested.state,
            on: .purchaseCompleted(purchase, updatedWallet)
        )
        #expect(completed.state == .ready(updatedWallet, products))
    }

    @Test
    func verifiedTransactionUpdatesRefreshTheReadyWallet() {
        let updatedWallet = BillingMachine.Wallet(
            availableCredits: 600,
            starterCredits: 100,
            starterGrantedAt: 1_000,
            updatedAt: 3_000
        )

        let ready = BillingMachine.transition(
            from: .ready(wallet, products),
            on: .purchaseCompleted(purchase, updatedWallet)
        )
        #expect(ready.state == .ready(updatedWallet, products))

        let pending = BillingMachine.transition(
            from: .pending(wallet, products, "credits_500"),
            on: .purchaseCompleted(purchase, updatedWallet)
        )
        #expect(pending.state == .ready(updatedWallet, products))
    }

    @Test
    func purchaseCancellationAndPendingStates() {
        let purchasing = BillingMachine.State.purchasing(
            wallet,
            products,
            "credits_500"
        )

        #expect(
            BillingMachine.transition(
                from: purchasing,
                on: .purchaseCancelled
            ).state == .ready(wallet, products)
        )
        #expect(
            BillingMachine.transition(
                from: purchasing,
                on: .purchasePending("credits_500")
            ).state == .pending(wallet, products, "credits_500")
        )
        #expect(
            BillingMachine.transition(
                from: .pending(wallet, products, "credits_500"),
                on: .dismissed
            ).state == .ready(wallet, products)
        )
    }

    @Test
    func restoreTransitions() {
        let restoring = BillingMachine.transition(
            from: .ready(wallet, products),
            on: .restoreRequested
        )
        #expect(restoring.state == .restoring(wallet, products))
        #expect(restoring.effect == .restore)

        let restored = BillingMachine.transition(
            from: restoring.state,
            on: .restoreCompleted(wallet)
        )
        #expect(restored.state == .ready(wallet, products))
    }

    @Test
    func failuresCanBeDismissedAndRetried() {
        let failed = BillingMachine.State.failed(
            wallet,
            products,
            "The store is unavailable."
        )

        #expect(
            BillingMachine.transition(from: failed, on: .dismissed).state
                == .ready(wallet, products)
        )
        #expect(
            BillingMachine.transition(from: failed, on: .appeared).effect
                == .load
        )
    }

    @Test
    func actorsLoadWalletAndProducts() async throws {
        let (loadedWallet, loadedProducts) = try await actors.load()

        #expect(loadedWallet == wallet)
        #expect(loadedProducts == products)
    }
}