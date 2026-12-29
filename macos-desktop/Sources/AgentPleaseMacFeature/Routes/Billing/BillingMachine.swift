import Foundation

public actor BillingMachine {
    public nonisolated struct Wallet: Equatable, Sendable {
        public let availableCredits: Int
        public let starterCredits: Int
        public let starterGrantedAt: Int64
        public let updatedAt: Int64

        public init(
            availableCredits: Int,
            starterCredits: Int,
            starterGrantedAt: Int64,
            updatedAt: Int64
        ) {
            self.availableCredits = availableCredits
            self.starterCredits = starterCredits
            self.starterGrantedAt = starterGrantedAt
            self.updatedAt = updatedAt
        }
    }

    public nonisolated struct Purchase: Equatable, Identifiable, Sendable {
        public let id: String
        public let store: String
        public let productID: String
        public let credits: Int
        public let amountCents: Int
        public let currency: String
        public let status: String
        public let purchasedAt: Int64
        public let refundedAt: Int64?

        public init(
            id: String,
            store: String,
            productID: String,
            credits: Int,
            amountCents: Int,
            currency: String,
            status: String,
            purchasedAt: Int64,
            refundedAt: Int64?
        ) {
            self.id = id
            self.store = store
            self.productID = productID
            self.credits = credits
            self.amountCents = amountCents
            self.currency = currency
            self.status = status
            self.purchasedAt = purchasedAt
            self.refundedAt = refundedAt
        }
    }

    public nonisolated struct SessionReceipt: Equatable, Identifiable, Sendable {
        public let id: String
        public let operation: String
        public let credits: Int
        public let status: String
        public let createdAt: Int64
        public let refundedAt: Int64?

        public init(
            id: String,
            operation: String,
            credits: Int,
            status: String,
            createdAt: Int64,
            refundedAt: Int64?
        ) {
            self.id = id
            self.operation = operation
            self.credits = credits
            self.status = status
            self.createdAt = createdAt
            self.refundedAt = refundedAt
        }
    }

    public nonisolated struct Data: Equatable, Sendable {
        public let wallet: Wallet
        public let purchases: [Purchase]
        public let sessions: [SessionReceipt]

        public init(wallet: Wallet, purchases: [Purchase], sessions: [SessionReceipt]) {
            self.wallet = wallet
            self.purchases = purchases
            self.sessions = sessions
        }
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case loading(previous: Data?)
        case ready(Data)
        case failed(previous: Data?, message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case appeared
        case refreshRequested
        case loaded(Result<Data, DesktopFeatureError>)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case load
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effects: [Effect]

        public init(state: State, effects: [Effect] = []) {
            self.state = state
            self.effects = effects
        }
    }

    public nonisolated struct Actors: Sendable {
        public var load: @Sendable () async throws -> Data

        public init(load: @escaping @Sendable () async throws -> Data) {
            self.load = load
        }
    }

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State = .idle

    public init(actors: Actors) {
        var capturedContinuation: AsyncStream<State>.Continuation?
        states = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
        self.actors = actors
    }

    public nonisolated static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.idle, .appeared), (.failed, .appeared), (.idle, .refreshRequested),
            (.failed, .refreshRequested):
            Transition(state: .loading(previous: nil), effects: [.load])
        case let (.ready(data), .refreshRequested):
            Transition(state: .loading(previous: data), effects: [.load])
        case let (.loading, .loaded(.success(data))):
            Transition(state: .ready(data))
        case let (.loading(previous), .loaded(.failure(error))):
            Transition(state: .failed(previous: previous, message: error.message))
        default:
            Transition(state: state)
        }
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        continuation.yield(state)
        for effect in transition.effects {
            Task { [weak self] in
                await self?.run(effect)
            }
        }
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case .load:
            do {
                send(.loaded(.success(try await actors.load())))
            } catch {
                send(
                    .loaded(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        }
    }
}

extension BillingMachine.Actors {
    public static func live(
        api: DesktopAPIClient,
        userID: String
    ) -> BillingMachine.Actors {
        BillingMachine.Actors { () async throws -> BillingMachine.Data in
            let wallet = try await loadWallet(api: api, userID: userID)
            let history = try await loadHistory(api: api, userID: userID)
            return BillingMachine.Data(
                wallet: wallet,
                purchases: history.purchases,
                sessions: history.sessions
            )
        }
    }

    private static func loadWallet(
        api: DesktopAPIClient,
        userID: String
    ) async throws -> BillingMachine.Wallet {
        let request: Components.Schemas.UserTransitionRequest =
            .billing_period_wallet_period_read(
                Components.Schemas.BillingWalletReadRequest(
                    _type: .billing_period_wallet_period_read,
                    payload: .init()
                )
            )
        let response = try await api.userTransition(request, userID: userID)
        switch response {
        case let .billing_period_wallet(value):
            return BillingMachine.Wallet(
                availableCredits: value.payload.wallet.availableCredits,
                starterCredits: value.payload.wallet.starterCredits,
                starterGrantedAt: Int64(value.payload.wallet.starterGrantedAt),
                updatedAt: Int64(value.payload.wallet.updatedAt)
            )
        case let .billing_period_failed(value):
            throw DesktopAPIError(
                statusCode: nil,
                body: nil,
                message: value.payload.error.message
            )
        default:
            throw DesktopAPIError(
                statusCode: nil,
                body: nil,
                message: "The Agent Please service returned an unexpected billing response."
            )
        }
    }

    private static func loadHistory(
        api: DesktopAPIClient,
        userID: String
    ) async throws -> (purchases: [BillingMachine.Purchase], sessions: [BillingMachine.SessionReceipt]) {
        let request: Components.Schemas.UserTransitionRequest =
            .billing_period_history_period_read(
                Components.Schemas.BillingHistoryReadRequest(
                    _type: .billing_period_history_period_read,
                    payload: .init(limit: 50)
                )
            )
        let response = try await api.userTransition(request, userID: userID)
        switch response {
        case let .billing_period_history(value):
            return (
                purchases: value.payload.purchases.map(purchase(from:)),
                sessions: value.payload.sessions.map(receipt(from:))
            )
        case let .billing_period_failed(value):
            throw DesktopAPIError(
                statusCode: nil,
                body: nil,
                message: value.payload.error.message
            )
        default:
            throw DesktopAPIError(
                statusCode: nil,
                body: nil,
                message: "The Agent Please service returned an unexpected billing response."
            )
        }
    }

    private static func purchase(
        from value: Components.Schemas.BillingPurchase
    ) -> BillingMachine.Purchase {
        let store: String
        switch value.store {
        case .apple: store = "apple"
        case .google: store = "google"
        }
        let status: String
        switch value.status {
        case .completed: status = "completed"
        case .refunded: status = "refunded"
        }
        return BillingMachine.Purchase(
            id: value.id,
            store: store,
            productID: value.productId,
            credits: value.credits,
            amountCents: value.amountCents,
            currency: value.currency,
            status: status,
            purchasedAt: Int64(value.purchasedAt),
            refundedAt: value.refundedAt.map { Int64($0) }
        )
    }

    private static func receipt(
        from value: Components.Schemas.BillingSessionReceipt
    ) -> BillingMachine.SessionReceipt {
        let operation: String
        switch value.operation {
        case .live: operation = "live"
        case .thinking: operation = "thinking"
        case .vision: operation = "vision"
        case .decision: operation = "decision"
        }
        let status: String
        switch value.status {
        case .charged: status = "charged"
        case .refunded: status = "refunded"
        }
        return BillingMachine.SessionReceipt(
            id: value.id,
            operation: operation,
            credits: value.credits,
            status: status,
            createdAt: Int64(value.createdAt),
            refundedAt: value.refundedAt.map { Int64($0) }
        )
    }
}
