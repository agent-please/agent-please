import Foundation
import Observation
import StoreKit

@MainActor
@Observable
public final class BillingMachine {
    public nonisolated static let productCredits: [String: Int] = [
        "credits_100": 100,
        "credits_500": 500,
        "credits_1000": 1000,
        "credits_10000": 10000
    ]

    public nonisolated static let productIDs: [String] = [
        "credits_100",
        "credits_500",
        "credits_1000",
        "credits_10000"
    ]

    public nonisolated struct Wallet: Equatable, Sendable {
        public let availableCredits: Int
        public let starterCredits: Int
        public let starterGrantedAt: Int
        public let updatedAt: Int

        public init(
            availableCredits: Int,
            starterCredits: Int,
            starterGrantedAt: Int,
            updatedAt: Int
        ) {
            self.availableCredits = availableCredits
            self.starterCredits = starterCredits
            self.starterGrantedAt = starterGrantedAt
            self.updatedAt = updatedAt
        }
    }

    public nonisolated struct Purchase: Equatable, Sendable {
        public let id: String
        public let store: String
        public let productId: String
        public let credits: Int
        public let amountCents: Int
        public let currency: String
        public let status: String
        public let purchasedAt: Int
        public let refundedAt: Int?

        public init(
            id: String,
            store: String,
            productId: String,
            credits: Int,
            amountCents: Int,
            currency: String,
            status: String,
            purchasedAt: Int,
            refundedAt: Int?
        ) {
            self.id = id
            self.store = store
            self.productId = productId
            self.credits = credits
            self.amountCents = amountCents
            self.currency = currency
            self.status = status
            self.purchasedAt = purchasedAt
            self.refundedAt = refundedAt
        }
    }

    public nonisolated struct SessionReceipt: Equatable, Sendable {
        public let id: String
        public let operation: String
        public let credits: Int
        public let status: String
        public let createdAt: Int
        public let refundedAt: Int?

        public init(
            id: String,
            operation: String,
            credits: Int,
            status: String,
            createdAt: Int,
            refundedAt: Int?
        ) {
            self.id = id
            self.operation = operation
            self.credits = credits
            self.status = status
            self.createdAt = createdAt
            self.refundedAt = refundedAt
        }
    }

    public nonisolated struct Failure: Equatable, Sendable {
        public let code: String
        public let message: String
        public let retryable: Bool

        public init(code: String, message: String, retryable: Bool) {
            self.code = code
            self.message = message
            self.retryable = retryable
        }
    }

    public nonisolated struct Product: Equatable, Identifiable, Sendable {
        public let id: String
        public let credits: Int
        public let displayPrice: String

        public init(id: String, credits: Int, displayPrice: String) {
            self.id = id
            self.credits = credits
            self.displayPrice = displayPrice
        }
    }

    public nonisolated enum PurchaseVerification: Equatable, Sendable {
        case apple(productID: String, transactionID: String)
        case google(productID: String, purchaseToken: String)
    }

    public nonisolated enum PurchaseOutcome: Equatable, Sendable {
        case purchased(Purchase, Wallet)
        case pending(String)
        case cancelled
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case loading
        case ready(Wallet, [Product])
        case purchasing(Wallet, [Product], String)
        case restoring(Wallet, [Product])
        case pending(Wallet, [Product], String)
        case failed(Wallet?, [Product], String)
    }

    public nonisolated enum Event: Sendable {
        case appeared
        case loadCompleted(Wallet, [Product])
        case loadFailed(String)
        case purchaseRequested(String)
        case purchaseCompleted(Purchase, Wallet)
        case purchasePending(String)
        case purchaseCancelled
        case purchaseFailed(String)
        case restoreRequested
        case restoreCompleted(Wallet)
        case restoreFailed(String)
        case dismissed
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case load
        case purchase(String)
        case restore
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?

        public init(state: State, effect: Effect? = nil) {
            self.state = state
            self.effect = effect
        }
    }

    public nonisolated struct Actors: Sendable {
        public var load: @MainActor () async throws -> (Wallet, [Product])
        public var purchase: @MainActor (
            _ productID: String
        ) async throws -> PurchaseOutcome
        public var restore: @MainActor () async throws -> Wallet
        public var observeTransactions: @MainActor (
            _ onVerified: @escaping @MainActor (Purchase, Wallet) -> Void
        ) async -> Void

        public init(
            load: @escaping @MainActor () async throws -> (Wallet, [Product]),
            purchase: @escaping @MainActor (
                _ productID: String
            ) async throws -> PurchaseOutcome,
            restore: @escaping @MainActor () async throws -> Wallet,
            observeTransactions: @escaping @MainActor (
                _ onVerified: @escaping @MainActor (Purchase, Wallet) -> Void
            ) async -> Void = { _ in }
        ) {
            self.load = load
            self.purchase = purchase
            self.restore = restore
            self.observeTransactions = observeTransactions
        }
    }

    public private(set) var state: State = .idle

    private let actors: Actors
    private var task: Task<Void, Never>?
    private var transactionTask: Task<Void, Never>?

    public init(actors: Actors) {
        self.actors = actors
    }

    public init(state: State, actors: Actors) {
        self.state = state
        self.actors = actors
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        if let effect = transition.effect {
            run(effect)
        }
    }

    public func startTransactionUpdates() {
        guard transactionTask == nil else { return }
        transactionTask = Task { [weak self] in
            guard let self else { return }
            await self.actors.observeTransactions { [weak self] purchase, wallet in
                self?.send(.purchaseCompleted(purchase, wallet))
            }
        }
    }

    public static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.idle, .appeared), (.failed, .appeared), (.ready, .appeared):
            return Transition(state: .loading, effect: .load)
        case let (.loading, .loadCompleted(wallet, products)):
            return Transition(state: .ready(wallet, products))
        case let (.loading, .loadFailed(message)):
            return Transition(state: .failed(nil, [], message))
        case let (.ready(wallet, products), .purchaseRequested(productID)):
            return Transition(
                state: .purchasing(wallet, products, productID),
                effect: .purchase(productID)
            )
        case let (.purchasing(_, products, _), .purchaseCompleted(_, wallet)),
             let (.ready(_, products), .purchaseCompleted(_, wallet)),
             let (.pending(_, products, _), .purchaseCompleted(_, wallet)):
            return Transition(state: .ready(wallet, products))
        case let (.purchasing(wallet, products, _), .purchasePending(productID)):
            return Transition(state: .pending(wallet, products, productID))
        case let (.purchasing(wallet, products, _), .purchaseCancelled):
            return Transition(state: .ready(wallet, products))
        case let (.purchasing(wallet, products, _), .purchaseFailed(message)):
            return Transition(state: .failed(wallet, products, message))
        case let (.ready(wallet, products), .restoreRequested):
            return Transition(
                state: .restoring(wallet, products),
                effect: .restore
            )
        case let (.restoring(_, products), .restoreCompleted(wallet)):
            return Transition(state: .ready(wallet, products))
        case let (.restoring(wallet, products), .restoreFailed(message)):
            return Transition(state: .failed(wallet, products, message))
        case let (.pending(wallet, products, _), .dismissed),
             let (.pending(wallet, products, _), .purchaseCancelled):
            return Transition(state: .ready(wallet, products))
        case let (.failed(wallet, products, _), .dismissed):
            return Transition(
                state: wallet.map { .ready($0, products) } ?? .idle
            )
        default:
            return Transition(state: state)
        }
    }

    private func run(_ effect: Effect) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            switch effect {
            case .load:
                do {
                    let (wallet, products) = try await actors.load()
                    send(.loadCompleted(wallet, products))
                } catch is CancellationError {
                    return
                } catch {
                    send(.loadFailed(
                        (error as? AgentPleaseAPIError)?.message
                            ?? error.localizedDescription
                    ))
                }
            case let .purchase(productID):
                do {
                    switch try await actors.purchase(productID) {
                    case let .purchased(purchase, wallet):
                        send(.purchaseCompleted(purchase, wallet))
                    case let .pending(productID):
                        send(.purchasePending(productID))
                    case .cancelled:
                        send(.purchaseCancelled)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    send(.purchaseFailed(
                        (error as? AgentPleaseAPIError)?.message
                            ?? error.localizedDescription
                    ))
                }
            case .restore:
                do {
                    send(.restoreCompleted(try await actors.restore()))
                } catch is CancellationError {
                    return
                } catch {
                    send(.restoreFailed(
                        (error as? AgentPleaseAPIError)?.message
                            ?? error.localizedDescription
                    ))
                }
            }
        }
    }
}

extension BillingMachine.Actors {
    @MainActor
    public static func live(
        userID: String,
        transport: any TransitionTransport = TransitionTransportMachine()
    ) -> BillingMachine.Actors {
        BillingMachine.Actors(
            load: {
                guard case let .billingWallet(wallet) = try await transport.perform(
                    .billingWalletRead,
                    userID: userID
                ) else {
                    throw AgentPleaseAPIError(
                        statusCode: 200,
                        body: nil,
                        message: "The server returned an unexpected billing wallet."
                    )
                }
                let products: [BillingMachine.Product]
                do {
                    let storeProducts = try await StoreKit.Product.products(
                        for: BillingMachine.productIDs
                    )
                    products = storeProducts.compactMap { product in
                        BillingMachine.productCredits[product.id].map {
                            BillingMachine.Product(
                                id: product.id,
                                credits: $0,
                                displayPrice: product.displayPrice
                            )
                        }
                    }
                    .sorted { $0.credits < $1.credits }
                } catch {
                    products = []
                }
                return (wallet, products)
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
                guard let accountToken = UUID(uuidString: userID) else {
                    throw AgentPleaseAPIError(
                        statusCode: nil,
                        body: nil,
                        message: "The account identifier is not a valid UUID."
                    )
                }
                let result = try await product.purchase(
                    options: [.appAccountToken(accountToken)]
                )
                switch result {
                case let .success(verification):
                    let transaction = try verification.payloadValue
                    guard case let .billingPurchaseCompleted(purchase, wallet) =
                        try await transport.perform(
                            .billingPurchaseVerify(
                                .apple(
                                    productID: product.id,
                                    transactionID: String(transaction.id)
                                )
                            ),
                            userID: userID
                        )
                    else {
                        throw AgentPleaseAPIError(
                            statusCode: 200,
                            body: nil,
                            message: "The server could not verify the purchase."
                        )
                    }
                    await transaction.finish()
                    return .purchased(purchase, wallet)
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
                try await AppStore.sync()
                var latestWallet: BillingMachine.Wallet?
                for await result in StoreKit.Transaction.all {
                    guard let transaction = try? result.payloadValue,
                          BillingMachine.productIDs.contains(
                            transaction.productID
                          )
                    else {
                        continue
                    }
                    guard case let .billingPurchaseCompleted(_, wallet) =
                        try await transport.perform(
                            .billingPurchaseVerify(
                                .apple(
                                    productID: transaction.productID,
                                    transactionID: String(transaction.id)
                                )
                            ),
                            userID: userID
                        )
                    else {
                        continue
                    }
                    latestWallet = wallet
                    await transaction.finish()
                }
                if let latestWallet {
                    return latestWallet
                }
                guard case let .billingWallet(wallet) = try await transport.perform(
                    .billingWalletRead,
                    userID: userID
                ) else {
                    throw AgentPleaseAPIError(
                        statusCode: 200,
                        body: nil,
                        message: "The server returned an unexpected billing wallet."
                    )
                }
                return wallet
            },
            observeTransactions: { onVerified in
                for await result in StoreKit.Transaction.updates {
                    guard let transaction = try? result.payloadValue,
                          BillingMachine.productIDs.contains(
                            transaction.productID
                          )
                    else {
                        continue
                    }
                    guard let response = try? await transport.perform(
                        .billingPurchaseVerify(
                            .apple(
                                productID: transaction.productID,
                                transactionID: String(transaction.id)
                            )
                        ),
                        userID: userID
                    ),
                        case let .billingPurchaseCompleted(purchase, wallet) =
                            response
                    else {
                        continue
                    }
                    await transaction.finish()
                    onVerified(purchase, wallet)
                }
            }
        )
    }
}