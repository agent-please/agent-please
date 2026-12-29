import Foundation

public actor ConversationHistoryMachine {
    public nonisolated enum State: Equatable, Sendable {
        case loading(conversations: [ConversationSummary])
        case ready(
            conversations: [ConversationSummary],
            selected: ConversationRecord?,
            errorMessage: String?
        )
        case loadingConversation(
            conversations: [ConversationSummary],
            conversationID: String
        )
        case confirmingDelete(
            conversations: [ConversationSummary],
            conversationID: String
        )
        case deleting(
            conversations: [ConversationSummary],
            conversationID: String
        )
        case failed(conversations: [ConversationSummary], message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case appeared
        case refreshRequested
        case conversationsLoaded(Result<[ConversationSummary], DesktopFeatureError>)
        case conversationRequested(String)
        case conversationLoaded(Result<ConversationRecord?, DesktopFeatureError>)
        case backRequested
        case deleteRequested(String)
        case deleteConfirmed
        case deleteCancelled
        case deleteCompleted(Result<String, DesktopFeatureError>)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case loadConversations
        case loadConversation(String)
        case deleteConversation(String)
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
        public var list: @Sendable () async throws -> [ConversationSummary]
        public var load: @Sendable (String) async throws -> ConversationRecord?
        public var delete: @Sendable (String) async throws -> Void

        public init(
            list: @escaping @Sendable () async throws -> [ConversationSummary],
            load: @escaping @Sendable (String) async throws -> ConversationRecord?,
            delete: @escaping @Sendable (String) async throws -> Void
        ) {
            self.list = list
            self.load = load
            self.delete = delete
        }
    }

    public nonisolated static let initialState = State.loading(conversations: [])

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State

    public init(
        state: State = ConversationHistoryMachine.initialState,
        actors: Actors
    ) {
        var capturedContinuation: AsyncStream<State>.Continuation?
        states = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
        self.state = state
        self.actors = actors
    }

    public nonisolated static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.loading, .appeared), (.failed, .appeared), (.ready, .refreshRequested):
            Transition(
                state: .loading(conversations: []),
                effects: [.loadConversations]
            )
        case let (.loading, .conversationsLoaded(.success(conversations))):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: nil,
                    errorMessage: nil
                )
            )
        case let (.loading(conversations), .conversationsLoaded(.failure(error))):
            Transition(state: .failed(conversations: conversations, message: error.message))
        case let (.ready(conversations, _, _), .conversationRequested(conversationID)):
            Transition(
                state: .loadingConversation(
                    conversations: conversations,
                    conversationID: conversationID
                ),
                effects: [.loadConversation(conversationID)]
            )
        case let (
            .loadingConversation(conversations, _),
            .conversationLoaded(.success(conversation?))
        ):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: conversation,
                    errorMessage: nil
                )
            )
        case let (.loadingConversation(conversations, _), .conversationLoaded(.success(nil))):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: nil,
                    errorMessage: "The conversation could not be found."
                )
            )
        case let (
            .loadingConversation(conversations, _),
            .conversationLoaded(.failure(error))
        ):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: nil,
                    errorMessage: error.message
                )
            )
        case let (.ready(conversations, .some, _), .backRequested):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: nil,
                    errorMessage: nil
                )
            )
        case let (.ready(conversations, _, _), .deleteRequested(conversationID)):
            Transition(
                state: .confirmingDelete(
                    conversations: conversations,
                    conversationID: conversationID
                )
            )
        case let (.confirmingDelete(conversations, conversationID), .deleteConfirmed):
            Transition(
                state: .deleting(
                    conversations: conversations,
                    conversationID: conversationID
                ),
                effects: [.deleteConversation(conversationID)]
            )
        case let (.confirmingDelete(conversations, _), .deleteCancelled):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: nil,
                    errorMessage: nil
                )
            )
        case let (.deleting(conversations, _), .deleteCompleted(.success(deletedID))):
            Transition(
                state: .ready(
                    conversations: conversations.filter { $0.id != deletedID },
                    selected: nil,
                    errorMessage: nil
                )
            )
        case let (.deleting(conversations, _), .deleteCompleted(.failure(error))):
            Transition(
                state: .ready(
                    conversations: conversations,
                    selected: nil,
                    errorMessage: error.message
                )
            )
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
        case .loadConversations:
            do {
                send(.conversationsLoaded(.success(try await actors.list())))
            } catch {
                send(
                    .conversationsLoaded(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .loadConversation(conversationID):
            do {
                send(
                    .conversationLoaded(
                        .success(try await actors.load(conversationID))
                    )
                )
            } catch {
                send(
                    .conversationLoaded(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .deleteConversation(conversationID):
            do {
                try await actors.delete(conversationID)
                send(.deleteCompleted(.success(conversationID)))
            } catch {
                send(
                    .deleteCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        }
    }
}

extension ConversationHistoryMachine.Actors {
    public static func live(
        store: any ConversationStore,
        userID: String
    ) -> ConversationHistoryMachine.Actors {
        ConversationHistoryMachine.Actors(
            list: { try await store.list(userID: userID) },
            load: { conversationID in
                try await store.load(userID: userID, conversationID: conversationID)
            },
            delete: { conversationID in
                try await store.delete(userID: userID, conversationID: conversationID)
            }
        )
    }
}
