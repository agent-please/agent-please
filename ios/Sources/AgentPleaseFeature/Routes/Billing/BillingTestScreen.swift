#if DEBUG
import Foundation
import StoreKit
import SwiftUI

public struct BillingTestScreen: View {
    @State private var machine: BillingMachine
    @State private var selectedProductID = BillingMachine.productIDs[0]
    @State private var transitions: [String]

    public init() {
        _machine = State(
            initialValue: BillingMachine(actors: .storeKitTest)
        )
        _transitions = State(initialValue: ["Idle"])
    }

    public var body: some View {
        Form {
            Section("Current state") {
                Text(stateDescription)
                    .accessibilityIdentifier("billing-test-state")
            }

            Section("Products") {
                Picker("Product", selection: $selectedProductID) {
                    ForEach(BillingMachine.productIDs, id: \.self) {
                        Text($0)
                    }
                }
                Button {
                    machine.send(.appeared)
                } label: {
                    Label(
                        "Load local StoreKit products",
                        systemImage: "arrow.clockwise"
                    )
                }
                Button {
                    machine.send(.purchaseRequested(selectedProductID))
                } label: {
                    Label(
                        "Purchase selected product",
                        systemImage: "creditcard"
                    )
                }
                .disabled(!canPurchase)
                Button {
                    machine.send(.restoreRequested)
                } label: {
                    Label(
                        "Restore local transactions",
                        systemImage: "clock.arrow.circlepath"
                    )
                }
                .disabled(!canRestore)
            }

            Section("Billing UI") {
                NavigationLink {
                    BillingScreen(machine: machine)
                } label: {
                    Label(
                        "Open billing UI",
                        systemImage: "rectangle.on.rectangle"
                    )
                }
            }

            Section("Simulated outcomes") {
                Button("Simulate pending approval") {
                    simulatePurchase(.purchasePending(selectedProductID))
                }
                Button("Simulate cancellation") {
                    simulatePurchase(.purchaseCancelled)
                }
                Button("Simulate purchase failure") {
                    simulatePurchase(
                        .purchaseFailed("Simulated purchase failure")
                    )
                }
                Button("Simulate loading failure") {
                    machine = BillingMachine(
                        state: .loading,
                        actors: .storeKitTest
                    )
                    machine.send(
                        .loadFailed("Simulated product loading failure")
                    )
                }
            }

            Section("State transitions") {
                ForEach(Array(transitions.enumerated()), id: \.offset) { _, entry in
                    Text(entry)
                        .font(.caption.monospaced())
                }
            }

            Section {
                Button("Reset test machine") {
                    transitions = ["Idle"]
                    machine = BillingMachine(actors: .storeKitTest)
                }
            }
        }
        .navigationTitle("Billing Test")
        .task {
            machine.startTransactionUpdates()
            if case .idle = machine.state {
                machine.send(.appeared)
            }
        }
        .onChange(of: machine.state) {
            transitions.insert(stateDescription, at: 0)
        }
    }

    private var stateDescription: String {
        switch machine.state {
        case .idle:
            "Idle"
        case .loading:
            "Loading"
        case let .ready(wallet, products):
            "Ready: \(wallet.availableCredits) credits, "
                + "\(products.count) products"
        case let .purchasing(wallet, products, productID):
            "Purchasing \(productID): \(wallet.availableCredits) credits, "
                + "\(products.count) products"
        case let .restoring(wallet, products):
            "Restoring: \(wallet.availableCredits) credits, "
                + "\(products.count) products"
        case let .pending(wallet, products, productID):
            "Pending \(productID): \(wallet.availableCredits) credits, "
                + "\(products.count) products"
        case let .failed(wallet, products, message):
            "Failed: \(message) "
                + "(\(wallet?.availableCredits ?? 0) credits, "
                + "\(products.count) products)"
        }
    }

    private var canPurchase: Bool {
        if case .ready = machine.state {
            true
        } else {
            false
        }
    }

    private var canRestore: Bool {
        if case .ready = machine.state {
            true
        } else {
            false
        }
    }

    private func simulatePurchase(_ event: BillingMachine.Event) {
        let wallet = BillingMachine.Wallet(
            availableCredits: 100,
            starterCredits: 100,
            starterGrantedAt: 0,
            updatedAt: 0
        )
        let products = BillingMachine.productIDs.enumerated().map {
            index, productID in
            BillingMachine.Product(
                id: productID,
                credits: BillingMachine.productCredits[productID] ?? 0,
                displayPrice: ["$0.99", "$4.99", "$9.99", "$99.99"][index]
            )
        }
        machine = BillingMachine(
            state: .purchasing(wallet, products, selectedProductID),
            actors: .storeKitTest
        )
        machine.send(event)
    }
}

extension BillingMachine.Actors {
    @MainActor static let storeKitTest = BillingMachine.Actors(
        load: {
            let storeProducts = try await StoreKit.Product.products(
                for: BillingMachine.productIDs
            )
            let products = storeProducts.compactMap { product in
                BillingMachine.productCredits[product.id].map {
                    BillingMachine.Product(
                        id: product.id,
                        credits: $0,
                        displayPrice: product.displayPrice
                    )
                }
            }
            .sorted { $0.credits < $1.credits }
            return (
                BillingMachine.Wallet(
                    availableCredits: 100,
                    starterCredits: 100,
                    starterGrantedAt: 0,
                    updatedAt: 0
                ),
                products
            )
        },
        purchase: { productID in
            guard let product = try await StoreKit.Product.products(
                for: [productID]
            ).first else {
                throw AgentPleaseAPIError(
                    statusCode: nil,
                    body: nil,
                    message: "The selected credit pack is not available."
                )
            }
            let result = try await product.purchase()
            switch result {
            case let .success(verification):
                let transaction = try verification.payloadValue
                await transaction.finish()
                let credits = BillingMachine.productCredits[productID] ?? 0
                let now = Int(Date().timeIntervalSince1970)
                return .purchased(
                    BillingMachine.Purchase(
                        id: String(transaction.id),
                        store: "apple-xcode",
                        productId: productID,
                        credits: credits,
                        amountCents: 0,
                        currency: "USD",
                        status: "verified",
                        purchasedAt: now,
                        refundedAt: nil
                    ),
                    BillingMachine.Wallet(
                        availableCredits: 100 + credits,
                        starterCredits: 100,
                        starterGrantedAt: 0,
                        updatedAt: now
                    )
                )
            case .pending:
                return .pending(productID)
            case .userCancelled:
                return .cancelled
            @unknown default:
                throw AgentPleaseAPIError(
                    statusCode: nil,
                    body: nil,
                    message: "The App Store returned an unknown purchase result."
                )
            }
        },
        restore: {
            var availableCredits = 100
            for await result in StoreKit.Transaction.all {
                guard let transaction = try? result.payloadValue else {
                    continue
                }
                availableCredits += BillingMachine.productCredits[
                    transaction.productID
                ] ?? 0
            }
            return BillingMachine.Wallet(
                availableCredits: availableCredits,
                starterCredits: 100,
                starterGrantedAt: 0,
                updatedAt: Int(Date().timeIntervalSince1970)
            )
        },
        observeTransactions: { onVerified in
            for await result in StoreKit.Transaction.updates {
                guard let transaction = try? result.payloadValue else {
                    continue
                }
                let credits = BillingMachine.productCredits[
                    transaction.productID
                ] ?? 0
                let now = Int(Date().timeIntervalSince1970)
                await transaction.finish()
                onVerified(
                    BillingMachine.Purchase(
                        id: String(transaction.id),
                        store: "apple-xcode",
                        productId: transaction.productID,
                        credits: credits,
                        amountCents: 0,
                        currency: "USD",
                        status: "verified",
                        purchasedAt: now,
                        refundedAt: nil
                    ),
                    BillingMachine.Wallet(
                        availableCredits: 100 + credits,
                        starterCredits: 100,
                        starterGrantedAt: 0,
                        updatedAt: now
                    )
                )
            }
        }
    )
}

#Preview {
    NavigationStack {
        BillingTestScreen()
    }
}
#endif