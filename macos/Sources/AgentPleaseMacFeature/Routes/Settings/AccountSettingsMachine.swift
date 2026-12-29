import Foundation

public actor AccountSettingsMachine {
    public nonisolated enum SaveState: Equatable, Sendable {
        case idle
        case saving
        case failed(String)
    }

    public nonisolated enum DeleteState: Equatable, Sendable {
        case idle
        case confirming
        case deleting
        case failed(String)
    }

    public nonisolated enum State: Equatable, Sendable {
        case editing(
            user: DesktopAuthUser,
            draftName: String,
            save: SaveState,
            delete: DeleteState
        )
        case deleted
    }

    public nonisolated enum Event: Equatable, Sendable {
        case nameChanged(String)
        case saveRequested
        case saveCompleted(Result<DesktopAuthUser, DesktopFeatureError>)
        case deleteRequested
        case deleteCancelled
        case deleteConfirmed
        case deleteCompleted(Result<Bool, DesktopFeatureError>)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case save(String)
        case delete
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
        public var save: @Sendable (String) async throws -> DesktopAuthUser
        public var delete: @Sendable () async throws -> Void

        public init(
            save: @escaping @Sendable (String) async throws -> DesktopAuthUser,
            delete: @escaping @Sendable () async throws -> Void
        ) {
            self.save = save
            self.delete = delete
        }
    }

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State

    public init(user: DesktopAuthUser, actors: Actors) {
        var capturedContinuation: AsyncStream<State>.Continuation?
        states = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
        state = .editing(
            user: user,
            draftName: user.name,
            save: .idle,
            delete: .idle
        )
        self.actors = actors
    }

    public nonisolated static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case let (
            .editing(user, _, save, delete),
            .nameChanged(name)
        ) where save != .saving && delete != .deleting:
            Transition(
                state: .editing(
                    user: user,
                    draftName: name,
                    save: .idle,
                    delete: .idle
                )
            )
        case let (
            .editing(user, draftName, save, .idle),
            .saveRequested
        ) where save != .saving
            && !draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            Transition(
                state: .editing(
                    user: user,
                    draftName: draftName,
                    save: .saving,
                    delete: .idle
                ),
                effects: [
                    .save(
                        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                ]
            )
        case let (
            .editing(_, _, .saving, delete),
            .saveCompleted(.success(updatedUser))
        ):
            Transition(
                state: .editing(
                    user: updatedUser,
                    draftName: updatedUser.name,
                    save: .idle,
                    delete: delete
                )
            )
        case let (
            .editing(user, draftName, .saving, delete),
            .saveCompleted(.failure(error))
        ):
            Transition(
                state: .editing(
                    user: user,
                    draftName: draftName,
                    save: .failed(error.message),
                    delete: delete
                )
            )
        case let (
            .editing(user, draftName, save, delete),
            .deleteRequested
        ) where delete != .confirming && delete != .deleting:
            Transition(
                state: .editing(
                    user: user,
                    draftName: draftName,
                    save: save,
                    delete: .confirming
                )
            )
        case let (
            .editing(user, draftName, save, .confirming),
            .deleteCancelled
        ):
            Transition(
                state: .editing(
                    user: user,
                    draftName: draftName,
                    save: save,
                    delete: .idle
                )
            )
        case let (
            .editing(user, draftName, save, .confirming),
            .deleteConfirmed
        ):
            Transition(
                state: .editing(
                    user: user,
                    draftName: draftName,
                    save: save,
                    delete: .deleting
                ),
                effects: [.delete]
            )
        case let (
            .editing(user, draftName, save, .deleting),
            .deleteCompleted(.failure(error))
        ):
            Transition(
                state: .editing(
                    user: user,
                    draftName: draftName,
                    save: save,
                    delete: .failed(error.message)
                )
            )
        case (.editing, .deleteCompleted(.success(true))):
            Transition(state: .deleted)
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
        case let .save(name):
            do {
                send(.saveCompleted(.success(try await actors.save(name))))
            } catch {
                send(
                    .saveCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case .delete:
            do {
                try await actors.delete()
                send(.deleteCompleted(.success(true)))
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

extension AccountSettingsMachine.Actors {
    public static func live(
        api: DesktopAPIClient,
        userID: String
    ) -> AccountSettingsMachine.Actors {
        AccountSettingsMachine.Actors(
            save: { name in
                let request: Components.Schemas.UserTransitionRequest =
                    .account_period_profile_period_update(
                        Components.Schemas.AccountProfileUpdateRequest(
                            _type: .account_period_profile_period_update,
                            payload: .init(name: name, displayName: name)
                        )
                    )
                let response = try await api.userTransition(request, userID: userID)
                switch response {
                case let .account_period_profile_period_updated(value):
                    let user = value.payload.user
                    return DesktopAuthUser(
                        id: user.id,
                        name: user.name,
                        displayName: user.displayName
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
                        message: "The Agent Please service returned an unexpected account response."
                    )
                }
            },
            delete: {
                let request: Components.Schemas.UserTransitionRequest =
                    .account_period_delete(
                        Components.Schemas.AccountDeleteRequest(
                            _type: .account_period_delete,
                            payload: .init()
                        )
                    )
                let response = try await api.userTransition(request, userID: userID)
                switch response {
                case .account_period_deleted:
                    return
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
                        message: "The Agent Please service returned an unexpected account response."
                    )
                }
            }
        )
    }
}
