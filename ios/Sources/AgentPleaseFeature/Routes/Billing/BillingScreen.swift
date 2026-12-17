import SwiftUI

public struct BillingScreen: View {
    private let machine: BillingMachine

    public init(machine: BillingMachine) {
        self.machine = machine
    }

    public var body: some View {
        Form {
            switch machine.state {
            case .idle, .loading:
                Section {
                    ProgressView("Loading credits…")
                        .frame(maxWidth: .infinity)
                }
            case let .ready(wallet, products),
                 let .purchasing(wallet, products, _),
                 let .restoring(wallet, products),
                 let .pending(wallet, products, _):
                walletSection(wallet)
                productsSection(products)
                restoreSection
            case let .failed(wallet, products, message):
                if let wallet {
                    walletSection(wallet)
                }
                if !products.isEmpty {
                    productsSection(products)
                }
                Section {
                    Text(message)
                        .foregroundStyle(BrandTheme.errorText)
                    Button("Try again") {
                        machine.send(.appeared)
                    }
                }
            }
        }
        .navigationTitle("Credits")
        .task {
            machine.startTransactionUpdates()
            machine.send(.appeared)
        }
    }

    @ViewBuilder
    private func walletSection(_ wallet: BillingMachine.Wallet) -> some View {
        Section {
            Image("AgentPCredits", bundle: .module)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 120, maxHeight: 120)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(wallet.availableCredits)")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("credits available")
                    .foregroundStyle(BrandTheme.secondaryText)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("Balance")
        } footer: {
            Text(
                "Starting a conversation uses 1 credit. Stopping and resuming it uses another credit."
            )
        }
    }

    @ViewBuilder
    private func productsSection(
        _ products: [BillingMachine.Product]
    ) -> some View {
        Section("Add credits") {
            if products.isEmpty {
                Text("Credit packs are unavailable right now.")
                    .foregroundStyle(BrandTheme.secondaryText)
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ],
                spacing: 12
            ) {
                ForEach(products) { product in
                    Button {
                        machine.send(.purchaseRequested(product.id))
                    } label: {
                        // * Apple's system payment sheet uses the app's App Store identity
                            // * and does not support per-product artwork.
                            VStack(spacing: 6) {
                            switch product.id {
                            case "credits_100":
                                Image(systemName: "sparkles")
                                    .font(.title2)
                            case "credits_500":
                                Image(systemName: "star")
                                    .font(.title2)
                            case "credits_1000":
                                Image(systemName: "crown")
                                    .font(.title2)
                            case "credits_10000":
                                Image(systemName: "diamond")
                                    .font(.title2)
                            default:
                                Image(systemName: "creditcard")
                                    .font(.title2)
                            }
                            Text(product.displayPrice)
                                .font(.headline)
                            Text("\(product.credits) credits")
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 96)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityLabel(
                        "\(product.credits) credits for \(product.displayPrice)"
                    )
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var restoreSection: some View {
        Section {
            Button {
                machine.send(.restoreRequested)
            } label: {
                Label("Restore purchases", systemImage: "arrow.clockwise")
            }
            .disabled(isBusy)
            if case let .pending(_, _, productID) = machine.state {
                Text(
                    "Purchase \(productID) is pending approval. Credits will appear after the store confirms it."
                )
                .foregroundStyle(BrandTheme.secondaryText)
                Button("Dismiss") {
                    machine.send(.dismissed)
                }
            }
            if case .purchasing = machine.state {
                ProgressView("Confirming purchase…")
            }
            if case .restoring = machine.state {
                ProgressView("Restoring purchases…")
            }
        } footer: {
            Text(
                "Purchases are verified by Agent Please before credits are added. Consumable credit packs can be restored if a previous confirmation was interrupted."
            )
        }
    }

    private var isBusy: Bool {
        switch machine.state {
        case .purchasing, .restoring:
            true
        case .idle, .loading, .ready, .pending, .failed:
            false
        }
    }
}

private let previewWallet = BillingMachine.Wallet(
    availableCredits: 240,
    starterCredits: 100,
    starterGrantedAt: 1_000,
    updatedAt: 2_000
)

private let previewProducts = [
    BillingMachine.Product(
        id: "credits_100",
        credits: 100,
        displayPrice: "$1.00"
    ),
    BillingMachine.Product(
        id: "credits_500",
        credits: 500,
        displayPrice: "$5.00"
    ),
    BillingMachine.Product(
        id: "credits_1000",
        credits: 1000,
        displayPrice: "$10.00"
    ),
    BillingMachine.Product(
        id: "credits_10000",
        credits: 10000,
        displayPrice: "$100.00"
    )
]

private let previewActors = BillingMachine.Actors(
    load: { (previewWallet, previewProducts) },
    purchase: { _ in .cancelled },
    restore: { previewWallet }
)

#Preview("Ready") {
    NavigationStack {
        BillingScreen(
            machine: BillingMachine(
                state: .ready(previewWallet, previewProducts),
                actors: previewActors
            )
        )
    }
}

#Preview("Pending") {
    NavigationStack {
        BillingScreen(
            machine: BillingMachine(
                state: .pending(previewWallet, previewProducts, "credits_500"),
                actors: previewActors
            )
        )
    }
}

#Preview("Failed") {
    NavigationStack {
        BillingScreen(
            machine: BillingMachine(
                state: .failed(
                    previewWallet,
                    previewProducts,
                    "The App Store is unavailable."
                ),
                actors: previewActors
            )
        )
    }
}