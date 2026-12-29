import Foundation

public actor DeviceEnrollmentMachine {
    public nonisolated struct StartedPairing: Equatable, Sendable {
        public let code: String
        public let pairingID: String
        public let expiresAt: Double
        public let link: URL

        public init(
            code: String,
            pairingID: String,
            expiresAt: Double,
            link: URL
        ) {
            self.code = code
            self.pairingID = pairingID
            self.expiresAt = expiresAt
            self.link = link
        }
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case starting
        case showing(StartedPairing)
        case cancelling(StartedPairing)
        case consumed(StartedPairing)
        case cancelled(StartedPairing)
        case expired(StartedPairing)
        case failed(String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case pairingRequested
        case pairingStarted(Result<StartedPairing, DesktopFeatureError>)
        case statusReceived(Result<String, DesktopFeatureError>)
        case cancelRequested
        case cancelCompleted(Result<Bool, DesktopFeatureError>)
        case dismissed
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case startPairing
        case waitForStatus(String)
        case cancel(String)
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
        public var startPairing: @Sendable () async throws -> StartedPairing
        public var waitForStatus: @Sendable (String) async throws -> String
        public var cancel: @Sendable (String) async throws -> Void

        public init(
            startPairing: @escaping @Sendable () async throws -> StartedPairing,
            waitForStatus: @escaping @Sendable (String) async throws -> String,
            cancel: @escaping @Sendable (String) async throws -> Void
        ) {
            self.startPairing = startPairing
            self.waitForStatus = waitForStatus
            self.cancel = cancel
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
        case (.idle, .pairingRequested),
             (.expired, .pairingRequested),
             (.failed, .pairingRequested):
            return Transition(state: .starting, effects: [.startPairing])
        case let (.starting, .pairingStarted(.success(pairing))):
            return Transition(
                state: .showing(pairing),
                effects: [.waitForStatus(pairing.pairingID)]
            )
        case let (.starting, .pairingStarted(.failure(error))):
            return Transition(state: .failed(error.message))
        case let (.showing(pairing), .statusReceived(.success(status))):
            switch status {
            case "consumed":
                return Transition(state: .consumed(pairing))
            case "cancelled":
                return Transition(state: .cancelled(pairing))
            default:
                return Transition(state: .expired(pairing))
            }
        case let (.showing, .statusReceived(.failure(error))):
            return Transition(state: .failed(error.message))
        case let (.showing(pairing), .cancelRequested):
            return Transition(
                state: .cancelling(pairing),
                effects: [.cancel(pairing.pairingID)]
            )
        case let (.cancelling(pairing), .cancelCompleted(.success(true))):
            return Transition(state: .cancelled(pairing))
        case let (.cancelling, .cancelCompleted(.failure(error))):
            return Transition(state: .failed(error.message))
        case (.consumed, .dismissed),
             (.cancelled, .dismissed),
             (.expired, .dismissed),
             (.failed, .dismissed):
            return Transition(state: .idle)
        default:
            return Transition(state: state)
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
        case .startPairing:
            do {
                send(
                    .pairingStarted(
                        .success(try await actors.startPairing())
                    )
                )
            } catch {
                send(
                    .pairingStarted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .waitForStatus(pairingID):
            do {
                send(
                    .statusReceived(
                        .success(try await actors.waitForStatus(pairingID))
                    )
                )
            } catch {
                send(
                    .statusReceived(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .cancel(pairingID):
            do {
                try await actors.cancel(pairingID)
                send(.cancelCompleted(.success(true)))
            } catch {
                send(
                    .cancelCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        }
    }
}

extension DeviceEnrollmentMachine.Actors {
    public static func live(
        api: DesktopAPIClient,
        userID: String,
        webBaseURL: URL
    ) -> DeviceEnrollmentMachine.Actors {
        DeviceEnrollmentMachine.Actors(
            startPairing: {
                let request: Components.Schemas.UserTransitionRequest =
                    .pairing_period_started(
                        Components.Schemas.PairingStartedRequest(
                            _type: .pairing_period_started,
                            payload: .init()
                        )
                    )
                let response = try await api.userTransition(
                    request,
                    userID: userID
                )
                switch response {
                case let .pairing_period_started(value):
                    let payload = value.payload
                    let link = URL(
                        string: "\(webBaseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/link#code=\(payload.code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? payload.code)"
                    )!
                    return DeviceEnrollmentMachine.StartedPairing(
                        code: payload.code,
                        pairingID: payload.pairingId,
                        expiresAt: payload.expiresAt,
                        link: link
                    )
                case let .billing_period_failed(value):
                    throw DesktopFeatureError(value.payload.error.message)
                default:
                    throw DesktopFeatureError(
                        "The Agent Please service returned an unexpected pairing response."
                    )
                }
            },
            waitForStatus: { pairingID in
                while true {
                    let request: Components.Schemas.UserTransitionRequest =
                        .pairing_period_status_period_requested(
                            Components.Schemas.PairingStatusRequest(
                                _type: .pairing_period_status_period_requested,
                                payload: .init(pairingId: pairingID)
                            )
                        )
                    let response = try await api.userTransition(
                        request,
                        userID: userID
                    )
                    let status: String
                    switch response {
                    case let .pairing_period_status(value):
                        switch value.payload.status {
                        case .pending, .claimed:
                            try await Task.sleep(for: .seconds(2))
                            continue
                        case .consumed:
                            status = "consumed"
                        case .cancelled:
                            status = "cancelled"
                        case .expired:
                            status = "expired"
                        case .failed:
                            status = "failed"
                        }
                    case let .billing_period_failed(value):
                        throw DesktopFeatureError(value.payload.error.message)
                    default:
                        throw DesktopFeatureError(
                            "The Agent Please service returned an unexpected pairing status."
                        )
                    }
                    return status
                }
            },
            cancel: { pairingID in
                let request: Components.Schemas.UserTransitionRequest =
                    .pairing_period_cancelled(
                        Components.Schemas.PairingCancelledRequest(
                            _type: .pairing_period_cancelled,
                            payload: .init(pairingId: pairingID)
                        )
                    )
                let response = try await api.userTransition(
                    request,
                    userID: userID
                )
                switch response {
                case .pairing_period_cancelled:
                    return
                case let .billing_period_failed(value):
                    throw DesktopFeatureError(value.payload.error.message)
                default:
                    throw DesktopFeatureError(
                        "The Agent Please service returned an unexpected pairing response."
                    )
                }
            }
        )
    }
}
