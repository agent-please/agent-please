import AVFoundation
import AppKit
import Foundation
import ScreenCaptureKit

public actor LiveConversationMachine {
    public nonisolated struct PendingConversation: Equatable, Sendable {
        public let runID: String
        public let conversationID: String
        public let userID: String
        public let context: String?
        public let startedAt: Int64

        public init(
            runID: String,
            conversationID: String,
            userID: String,
            context: String?,
            startedAt: Int64
        ) {
            self.runID = runID
            self.conversationID = conversationID
            self.userID = userID
            self.context = context
            self.startedAt = startedAt
        }
    }

    public nonisolated enum Transport: Equatable, Sendable {
        case relayWebSocket(URL)
        case unsupported
    }

    public nonisolated struct LiveSession: Equatable, Sendable {
        public let sessionID: String
        public let provider: String
        public let transport: Transport

        public init(sessionID: String, provider: String, transport: Transport) {
            self.sessionID = sessionID
            self.provider = provider
            self.transport = transport
        }
    }

    public nonisolated struct TranscriptMessage: Equatable, Sendable {
        public let role: String
        public let text: String

        public init(role: String, text: String) {
            self.role = role
            self.text = text
        }
    }

    public nonisolated enum VisualKind: Equatable, Sendable {
        case camera
        case screen

        public var label: String {
            switch self {
            case .camera: "Camera"
            case .screen: "Screen"
            }
        }
    }

    public nonisolated enum VisualState: Equatable, Sendable {
        case off
        case starting(VisualKind)
        case active(VisualKind)
        case failed(kind: VisualKind, message: String)
    }

    public nonisolated struct PendingComputerUse: Equatable, Sendable {
        public let id: String
        public let callID: String
        public let goal: String
        public let risk: ComputerUseMachine.Risk

        public init(
            id: String,
            callID: String,
            goal: String,
            risk: ComputerUseMachine.Risk
        ) {
            self.id = id
            self.callID = callID
            self.goal = goal
            self.risk = risk
        }
    }

    public nonisolated struct LiveContext: Equatable, Sendable {
        public let runID: String
        public let conversationID: String
        public let userID: String
        public let session: LiveSession
        public let startedAt: Int64
        public var transcript: [TranscriptMessage]
        public var muted: Bool
        public var visual: VisualState
        public var computerUseConfirmation: PendingComputerUse?

        public init(
            pending: PendingConversation,
            session: LiveSession
        ) {
            runID = pending.runID
            conversationID = pending.conversationID
            userID = pending.userID
            self.session = session
            startedAt = pending.startedAt
            transcript = []
            muted = false
            visual = .off
            computerUseConfirmation = nil
        }

        public var conversationRecord: ConversationRecord {
            ConversationRecord(
                id: conversationID,
                userID: userID,
                provider: session.provider,
                createdAt: startedAt,
                updatedAt: Int64(Date().timeIntervalSince1970 * 1000),
                messages: transcript.map {
                    ConversationMessage(role: $0.role, text: $0.text)
                }
            )
        }

        public var continuationContext: String {
            let text = transcript
                .filter { $0.role != "tool" }
                .suffix(20)
                .map { message in
                    let speaker: String
                    switch message.role {
                    case "user": speaker = "You"
                    case "assistant": speaker = "Agent P"
                    default: speaker = "System"
                    }
                    return "\(speaker): \(message.text)"
                }
                .joined(separator: "\n")
            let context = """
                Continue from this earlier conversation. Do not acknowledge or repeat this context unless the user asks; wait for the user's next message.

                \(text)
                """
            return String(context.suffix(12_000))
        }
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case requestingPermission(PendingConversation)
        case creatingSession(PendingConversation)
        case connecting(LiveContext)
        case listening(LiveContext)
        case thinking(LiveContext)
        case speaking(LiveContext)
        case ended(LiveContext, reason: String?)
        case failed(LiveContext?, message: String, retryable: Bool)
    }

    public nonisolated struct ConnectionHandle: Sendable {
        public let sendAudio: @Sendable (Data) async throws -> Void
        public let sendVideo: @Sendable (Data, String) async throws -> Void
        public let sendToolResponse:
            @Sendable (String, String, String) async throws -> Void
        public let close: @Sendable () async -> Void

        public init(
            sendAudio: @escaping @Sendable (Data) async throws -> Void,
            sendVideo: @escaping @Sendable (Data, String) async throws -> Void,
            sendToolResponse: @escaping @Sendable (String, String, String)
                async throws -> Void,
            close: @escaping @Sendable () async -> Void
        ) {
            self.sendAudio = sendAudio
            self.sendVideo = sendVideo
            self.sendToolResponse = sendToolResponse
            self.close = close
        }
    }

    public nonisolated struct AudioHandle: Sendable {
        public let stopCapture: @Sendable () -> Void
        public let play: @Sendable (Data) -> Void
        public let flush: @Sendable () -> Void
        public let stop: @Sendable () -> Void

        public init(
            stopCapture: @escaping @Sendable () -> Void,
            play: @escaping @Sendable (Data) -> Void,
            flush: @escaping @Sendable () -> Void,
            stop: @escaping @Sendable () -> Void
        ) {
            self.stopCapture = stopCapture
            self.play = play
            self.flush = flush
            self.stop = stop
        }
    }

    public nonisolated struct VisualCaptureHandle: Sendable {
        public let kind: VisualKind
        public let stop: @Sendable () -> Void

        public init(kind: VisualKind, stop: @escaping @Sendable () -> Void) {
            self.kind = kind
            self.stop = stop
        }
    }

    public nonisolated enum Event: Sendable {
        case startRequested(userID: String, context: String?)
        case startPrepared(PendingConversation)
        case permissionCompleted(runID: String, Result<Void, DesktopFeatureError>)
        case sessionCreated(runID: String, Result<LiveSession, DesktopFeatureError>)
        case connectionEstablished(
            runID: String,
            Result<ConnectionHandle, DesktopFeatureError>
        )
        case transportOpened(runID: String)
        case transportClosed(runID: String)
        case transportFailed(runID: String, String)
        case relayFrame(runID: String, Data)
        case audioStarted(runID: String, Result<AudioHandle, DesktopFeatureError>)
        case audioCaptured(runID: String, Data)
        case audioFailed(runID: String, String)
        case muteToggled
        case endRequested
        case visualStartRequested(VisualKind)
        case visualStopRequested
        case visualCaptureStarted(
            runID: String,
            VisualKind,
            Result<VisualCaptureHandle, DesktopFeatureError>
        )
        case visualFrameCaptured(runID: String, Data, mimeType: String)
        case searchCompleted(
            runID: String,
            callID: String,
            Result<String, DesktopFeatureError>
        )
        case computerUseCompleted(
            runID: String,
            callID: String,
            Result<String, DesktopFeatureError>
        )
        case computerUseConfirmationRequested(
            runID: String,
            confirmation: PendingComputerUse
        )
        case computerUseConfirmationResolved(
            runID: String,
            confirmationID: String,
            approved: Bool
        )
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case requestPermission(runID: String)
        case createSession(PendingConversation)
        case connect(runID: String, LiveSession)
        case startAudio(runID: String)
        case sendAudio(Data)
        case playAudio(Data)
        case flushAudio
        case stopAudio
        case disconnect
        case saveConversation(ConversationRecord)
        case sendVideo(Data, mimeType: String)
        case startVisual(runID: String, VisualKind)
        case stopVisual
        case sendToolResponse(name: String, callID: String, responseJSON: String)
        case runSearch(runID: String, callID: String, query: String)
        case runComputerUse(
            runID: String,
            callID: String,
            goal: String,
            inputs: [String: String]
        )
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
        public var requestPermission: @Sendable () async throws -> Void
        public var createSession: @Sendable (PendingConversation) async throws -> LiveSession
        public var connect:
            @Sendable (LiveSession, @escaping @Sendable (Event) -> Void, String)
                async throws -> ConnectionHandle
        public var startAudio:
            @Sendable (@escaping @Sendable (Event) -> Void, String)
                async throws -> AudioHandle
        public var saveConversation: @Sendable (ConversationRecord) async throws -> Void
        public var startVisual:
            @Sendable (
                VisualKind,
                @escaping @Sendable (Event) -> Void,
                String
            ) async throws -> VisualCaptureHandle
        public var search: @Sendable (String) async throws -> String
        public var runComputerUse:
            @Sendable (
                String,
                [String: String],
                @escaping @Sendable (ComputerUseMachine.Risk) async -> Bool
            ) async throws -> String

        public init(
            requestPermission: @escaping @Sendable () async throws -> Void,
            createSession: @escaping @Sendable (PendingConversation)
                async throws -> LiveSession,
            connect: @escaping @Sendable (
                LiveSession,
                @escaping @Sendable (Event) -> Void,
                String
            ) async throws -> ConnectionHandle,
            startAudio: @escaping @Sendable (
                @escaping @Sendable (Event) -> Void,
                String
            ) async throws -> AudioHandle,
            saveConversation: @escaping @Sendable (ConversationRecord)
                async throws -> Void,
            startVisual: @escaping @Sendable (
                VisualKind,
                @escaping @Sendable (Event) -> Void,
                String
            ) async throws -> VisualCaptureHandle,
            search: @escaping @Sendable (String) async throws -> String,
            runComputerUse: @escaping @Sendable (
                String,
                [String: String],
                @escaping @Sendable (ComputerUseMachine.Risk) async -> Bool
            ) async throws -> String = { _, _, _ in
                throw DesktopFeatureError(
                    "Computer use is not available in this session."
                )
            }
        ) {
            self.requestPermission = requestPermission
            self.createSession = createSession
            self.connect = connect
            self.startAudio = startAudio
            self.saveConversation = saveConversation
            self.startVisual = startVisual
            self.search = search
            self.runComputerUse = runComputerUse
        }
    }

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State = .idle
    private var connection: ConnectionHandle?
    private var audio: AudioHandle?
    private var visual: VisualCaptureHandle?
    private var computerUseConfirmationContinuations:
        [String: CheckedContinuation<Bool, Never>] = [:]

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
        case (.idle, let .startPrepared(pending)),
             (.ended, let .startPrepared(pending)),
             (.failed, let .startPrepared(pending)):
            return Transition(
                state: .requestingPermission(pending),
                effects: [.requestPermission(runID: pending.runID)]
            )
        case let (.requestingPermission(pending),
                  .permissionCompleted(runID, .success)) where runID == pending.runID:
            return Transition(
                state: .creatingSession(pending),
                effects: [.createSession(pending)]
            )
        case let (.requestingPermission(pending),
                  .permissionCompleted(runID, .failure(error))) where runID == pending.runID:
            return Transition(
                state: .failed(nil, message: error.message, retryable: true)
            )
        case let (.creatingSession(pending),
                  .sessionCreated(runID, .success(session))) where runID == pending.runID:
            let context = LiveContext(pending: pending, session: session)
            return Transition(
                state: .connecting(context),
                effects: [.connect(runID: context.runID, session)]
            )
        case let (.creatingSession(pending),
                  .sessionCreated(runID, .failure(error))) where runID == pending.runID:
            return Transition(
                state: .failed(nil, message: error.message, retryable: true)
            )
        case let (.connecting(context),
                  .connectionEstablished(runID, .failure(error))) where runID == context.runID:
            return Transition(
                state: .failed(context, message: error.message, retryable: true),
                effects: [.disconnect]
            )
        case let (.connecting(context),
                  .transportOpened(runID)) where runID == context.runID:
            return Transition(
                state: .listening(context),
                effects: [.startAudio(runID: context.runID)]
            )
        case let (.connecting(context),
                  .transportFailed(runID, message)) where runID == context.runID:
            return Transition(
                state: .failed(context, message: message, retryable: true),
                effects: [.disconnect]
            )
        case let (.connecting(context),
                  .transportClosed(runID)) where runID == context.runID:
            return Transition(
                state: .ended(context, reason: nil),
                effects: [.disconnect, .saveConversation(context.conversationRecord)]
            )
        case let (.listening(context), .audioCaptured(runID, data)),
             let (.thinking(context), .audioCaptured(runID, data)),
             let (.speaking(context), .audioCaptured(runID, data)):
            guard runID == context.runID, !context.muted else {
                return Transition(state: state)
            }
            return Transition(state: state, effects: [.sendAudio(data)])
        case let (.listening(context), .muteToggled),
             let (.thinking(context), .muteToggled),
             let (.speaking(context), .muteToggled):
            var context = context
            context.muted.toggle()
            switch state {
            case .listening: return Transition(state: .listening(context))
            case .thinking: return Transition(state: .thinking(context))
            case .speaking: return Transition(state: .speaking(context))
            default: return Transition(state: state)
            }
        case let (.listening(context), .relayFrame(runID, data)),
             let (.thinking(context), .relayFrame(runID, data)),
             let (.speaking(context), .relayFrame(runID, data)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            return relayFrameTransition(state: state, context: context, data: data)
        case let (.listening(context), .transportClosed(runID)),
             let (.thinking(context), .transportClosed(runID)),
             let (.speaking(context), .transportClosed(runID)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            return Transition(
                state: .ended(context, reason: nil),
                effects: [
                    .stopAudio,
                    .disconnect,
                    .saveConversation(context.conversationRecord),
                ]
            )
        case let (.listening(context), .transportFailed(runID, message)),
             let (.thinking(context), .transportFailed(runID, message)),
             let (.speaking(context), .transportFailed(runID, message)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            return Transition(
                state: .failed(context, message: message, retryable: true),
                effects: [
                    .stopAudio,
                    .disconnect,
                    .saveConversation(context.conversationRecord),
                ]
            )
        case let (.listening(context), .audioStarted(runID, .failure(error))),
             let (.thinking(context), .audioStarted(runID, .failure(error))),
             let (.speaking(context), .audioStarted(runID, .failure(error))):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            return Transition(
                state: .failed(context, message: error.message, retryable: true),
                effects: [
                    .stopAudio,
                    .disconnect,
                    .saveConversation(context.conversationRecord),
                ]
            )
        case let (.listening(context), .audioFailed(runID, message)),
             let (.thinking(context), .audioFailed(runID, message)),
             let (.speaking(context), .audioFailed(runID, message)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            return Transition(
                state: .failed(context, message: message, retryable: true),
                effects: [
                    .stopAudio,
                    .disconnect,
                    .saveConversation(context.conversationRecord),
                ]
            )
        case let (.listening(context), .visualStartRequested(kind)),
             let (.thinking(context), .visualStartRequested(kind)),
             let (.speaking(context), .visualStartRequested(kind)):
            var context = context
            context.visual = .starting(kind)
            let next: State
            switch state {
            case .listening: next = .listening(context)
            case .thinking: next = .thinking(context)
            case .speaking: next = .speaking(context)
            default: next = state
            }
            return Transition(
                state: next,
                effects: [.startVisual(runID: context.runID, kind)]
            )
        case let (.listening(context), .visualCaptureStarted(runID, kind, result)),
             let (.thinking(context), .visualCaptureStarted(runID, kind, result)),
             let (.speaking(context), .visualCaptureStarted(runID, kind, result)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            var context = context
            switch result {
            case .success:
                context.visual = .active(kind)
            case let .failure(error):
                context.visual = .failed(kind: kind, message: error.message)
            }
            switch state {
            case .listening: return Transition(state: .listening(context))
            case .thinking: return Transition(state: .thinking(context))
            case .speaking: return Transition(state: .speaking(context))
            default: return Transition(state: state)
            }
        case let (.listening(context), .visualStopRequested),
             let (.thinking(context), .visualStopRequested),
             let (.speaking(context), .visualStopRequested):
            var context = context
            context.visual = .off
            switch state {
            case .listening:
                return Transition(state: .listening(context), effects: [.stopVisual])
            case .thinking:
                return Transition(state: .thinking(context), effects: [.stopVisual])
            case .speaking:
                return Transition(state: .speaking(context), effects: [.stopVisual])
            default:
                return Transition(state: state)
            }
        case let (.listening(context), .visualFrameCaptured(runID, data, mimeType)),
             let (.thinking(context), .visualFrameCaptured(runID, data, mimeType)),
             let (.speaking(context), .visualFrameCaptured(runID, data, mimeType)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            guard case .active = context.visual else {
                return Transition(state: state)
            }
            return Transition(
                state: state,
                effects: [.sendVideo(data, mimeType: mimeType)]
            )
        case let (.listening(context), .searchCompleted(runID, callID, result)),
             let (.thinking(context), .searchCompleted(runID, callID, result)),
             let (.speaking(context), .searchCompleted(runID, callID, result)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            let responseJSON: String
            switch result {
            case let .success(results):
                responseJSON = "{\"status\":\"ok\",\"results\":\(results)}"
            case let .failure(error):
                responseJSON = """
                    {"status":"error","error":\(jsonEscaped(error.message))}
                    """
            }
            return Transition(
                state: state,
                effects: [
                    .sendToolResponse(
                        name: "web_search",
                        callID: callID,
                        responseJSON: responseJSON
                    )
                ]
            )
        case let (.listening(context), .computerUseCompleted(runID, callID, result)),
             let (.thinking(context), .computerUseCompleted(runID, callID, result)),
             let (.speaking(context), .computerUseCompleted(runID, callID, result)):
            guard runID == context.runID else {
                return Transition(state: state)
            }
            var clearedContext = context
            clearedContext.computerUseConfirmation = nil
            let nextState: State
            switch state {
            case .listening:
                nextState = .listening(clearedContext)
            case .thinking:
                nextState = .thinking(clearedContext)
            case .speaking:
                nextState = .speaking(clearedContext)
            default:
                nextState = state
            }
            let responseJSON: String
            switch result {
            case let .success(message):
                responseJSON = "{\"status\":\"ok\",\"result\":\(jsonEscaped(message))}"
            case let .failure(error):
                responseJSON = """
                    {"status":"error","error":\(jsonEscaped(error.message))}
                    """
            }
            return Transition(
                state: nextState,
                effects: [
                    .sendToolResponse(
                        name: "computer_use",
                        callID: callID,
                        responseJSON: responseJSON
                    )
                ]
            )
        case let (
            .thinking(context),
            .computerUseConfirmationRequested(runID, confirmation)
        ) where runID == context.runID:
            var context = context
            context.computerUseConfirmation = confirmation
            return Transition(state: .thinking(context))
        case let (
            .thinking(context),
            .computerUseConfirmationResolved(runID, confirmationID, _)
        ) where runID == context.runID
            && context.computerUseConfirmation?.id == confirmationID:
            var context = context
            context.computerUseConfirmation = nil
            return Transition(state: .thinking(context))
        case let (.listening(context), .endRequested),
             let (.thinking(context), .endRequested),
             let (.speaking(context), .endRequested):
            return Transition(
                state: .ended(context, reason: "Ended by user"),
                effects: [
                    .stopAudio,
                    .stopVisual,
                    .disconnect,
                    .saveConversation(context.conversationRecord),
                ]
            )
        default:
            return Transition(state: state)
        }
    }

    public func send(_ event: Event) {
        let preparedEvent: Event
        switch event {
        case let .startRequested(userID, context):
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            preparedEvent = .startPrepared(
                PendingConversation(
                    runID: UUID().uuidString,
                    conversationID: UUID().uuidString,
                    userID: userID,
                    context: context,
                    startedAt: now
                )
            )
        default:
            preparedEvent = event
        }
                switch preparedEvent {
                case let .computerUseConfirmationResolved(_, confirmationID, approved):
                    computerUseConfirmationContinuations
            .removeValue(forKey: confirmationID)?
            .resume(returning: approved)
                case .endRequested:
                    for continuation in computerUseConfirmationContinuations.values {
            continuation.resume(returning: false)
                    }
                    computerUseConfirmationContinuations.removeAll()
                default:
                    break
                }
        if let runID = runID(for: preparedEvent), runID == currentRunID {
            switch preparedEvent {
            case let .connectionEstablished(_, .success(handle)):
                connection = handle
            case let .audioStarted(_, .success(handle)):
                audio = handle
            case let .visualCaptureStarted(_, _, .success(handle)):
                visual = handle
            default:
                break
            }
        }
        let transition = Self.transition(from: state, on: preparedEvent)
        state = transition.state
        continuation.yield(state)
        for effect in transition.effects {
            Task { [weak self] in
                await self?.run(effect)
            }
        }
    }

    private var currentRunID: String? {
        switch state {
        case let .requestingPermission(pending), let .creatingSession(pending):
            pending.runID
        case let .connecting(context), let .listening(context),
             let .thinking(context), let .speaking(context),
             let .ended(context, _):
            context.runID
        case let .failed(context?, _, _):
            context.runID
        default:
            nil
        }
    }

    private func runID(for event: Event) -> String? {
        switch event {
        case let .startPrepared(pending): pending.runID
        case let .permissionCompleted(runID, _),
             let .sessionCreated(runID, _),
             let .connectionEstablished(runID, _),
             let .transportOpened(runID),
             let .transportClosed(runID),
             let .transportFailed(runID, _),
             let .relayFrame(runID, _),
             let .audioStarted(runID, _),
             let .audioCaptured(runID, _),
             let .audioFailed(runID, _),
             let .visualCaptureStarted(runID, _, _),
             let .visualFrameCaptured(runID, _, _),
             let .searchCompleted(runID, _, _),
             let .computerUseCompleted(runID, _, _),
             let .computerUseConfirmationRequested(runID, _),
             let .computerUseConfirmationResolved(runID, _, _):
            runID
        default:
            nil
        }
    }

    private func eventSink() -> @Sendable (Event) -> Void {
        { [weak self] event in
            Task {
                await self?.send(event)
            }
        }
    }

    private func requestComputerUseConfirmation(
        runID: String,
        confirmation: PendingComputerUse
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            computerUseConfirmationContinuations[confirmation.id] = continuation
            send(
                .computerUseConfirmationRequested(
                    runID: runID,
                    confirmation: confirmation
                )
            )
        }
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case let .requestPermission(runID):
            do {
                try await actors.requestPermission()
                send(.permissionCompleted(runID: runID, .success(())))
            } catch {
                send(
                    .permissionCompleted(
                        runID: runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .createSession(pending):
            do {
                send(
                    .sessionCreated(
                        runID: pending.runID,
                        .success(try await actors.createSession(pending))
                    )
                )
            } catch {
                send(
                    .sessionCreated(
                        runID: pending.runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .connect(runID, session):
            do {
                let handle = try await actors.connect(
                    session,
                    eventSink(),
                    runID
                )
                connection = handle
                send(.connectionEstablished(runID: runID, .success(handle)))
            } catch {
                send(
                    .connectionEstablished(
                        runID: runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .startAudio(runID):
            do {
                let handle = try await actors.startAudio(eventSink(), runID)
                audio = handle
                send(.audioStarted(runID: runID, .success(handle)))
            } catch {
                send(
                    .audioStarted(
                        runID: runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .sendAudio(data):
            try? await connection?.sendAudio(data)
        case let .playAudio(data):
            audio?.play(data)
        case .flushAudio:
            audio?.flush()
        case .stopAudio:
            audio?.stop()
            audio = nil
        case .disconnect:
            await connection?.close()
            connection = nil
        case let .saveConversation(record):
            try? await actors.saveConversation(record)
        case let .sendVideo(data, mimeType):
            try? await connection?.sendVideo(data, mimeType)
        case let .startVisual(runID, kind):
            do {
                let handle = try await actors.startVisual(
                    kind,
                    eventSink(),
                    runID
                )
                visual = handle
                send(
                    .visualCaptureStarted(
                        runID: runID,
                        kind,
                        .success(handle)
                    )
                )
            } catch {
                send(
                    .visualCaptureStarted(
                        runID: runID,
                        kind,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case .stopVisual:
            visual?.stop()
            visual = nil
        case let .sendToolResponse(name, callID, responseJSON):
            try? await connection?.sendToolResponse(name, callID, responseJSON)
        case let .runSearch(runID, callID, query):
            do {
                let results = try await actors.search(query)
                send(
                    .searchCompleted(
                        runID: runID,
                        callID: callID,
                        .success(results)
                    )
                )
            } catch {
                send(
                    .searchCompleted(
                        runID: runID,
                        callID: callID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .runComputerUse(runID, callID, goal, inputs):
            do {
                let result = try await actors.runComputerUse(
                    goal,
                    inputs
                ) { [weak self] risk in
                    guard let self else {
                        return false
                    }
                    let confirmation = PendingComputerUse(
                        id: UUID().uuidString,
                        callID: callID,
                        goal: goal,
                        risk: risk
                    )
                    return await self.requestComputerUseConfirmation(
                        runID: runID,
                        confirmation: confirmation
                    )
                }
                send(
                    .computerUseCompleted(
                        runID: runID,
                        callID: callID,
                        .success(result)
                    )
                )
            } catch {
                send(
                    .computerUseCompleted(
                        runID: runID,
                        callID: callID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        }
    }
}

private func relayFrameTransition(
    state: LiveConversationMachine.State,
    context: LiveConversationMachine.LiveContext,
    data: Data
) -> LiveConversationMachine.Transition {
    typealias Transition = LiveConversationMachine.Transition
    typealias State = LiveConversationMachine.State
    typealias Effect = LiveConversationMachine.Effect
    guard
        let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
        let type = value["type"] as? String
    else {
        return Transition(
            state: .failed(
                context,
                message: "The live relay sent invalid JSON.",
                retryable: false
            ),
            effects: [.stopAudio, .disconnect]
        )
    }
    switch type {
    case "audio":
        guard
            let encoded = value["audio"] as? String,
            let audio = Data(base64Encoded: encoded)
        else {
            return Transition(
                state: .failed(
                    context,
                    message: "The relay audio event had no valid audio.",
                    retryable: false
                ),
                effects: [.stopAudio, .disconnect]
            )
        }
        return Transition(
            state: .speaking(context),
            effects: [.playAudio(audio)]
        )
    case "transcript":
        let role = (value["role"] as? String ?? "system").lowercased()
        let text = value["text"] as? String ?? ""
        var context = context
        if !text.isEmpty {
            context.transcript.append(
                LiveConversationMachine.TranscriptMessage(role: role, text: text)
            )
        }
        switch role {
        case "assistant":
            return Transition(state: .speaking(context))
        case "user":
            return Transition(state: .listening(context))
        default:
            return Transition(state: state)
        }
    case "turn_complete":
        return Transition(state: .listening(context), effects: [.flushAudio])
    case "tool_call":
        let name = value["name"] as? String ?? ""
        let callID = value["callId"] as? String ?? ""
        let arguments = value["arguments"] as? [String: Any]
        if name == "computer_use" {
            let goal = arguments?["goal"] as? String ?? ""
            let inputs = arguments?["inputs"] as? [String: String] ?? [:]
            guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return Transition(
                    state: state,
                    effects: [
                        .sendToolResponse(
                            name: name,
                            callID: callID,
                            responseJSON:
                                "{\"status\":\"error\",\"error\":\"computer_use requires a non-empty goal.\"}"
                        )
                    ]
                )
            }
            return Transition(
                state: .thinking(context),
                effects: [
                    .runComputerUse(
                        runID: context.runID,
                        callID: callID,
                        goal: goal,
                        inputs: inputs
                    )
                ]
            )
        }
        guard name == "web_search" else {
            return Transition(
                state: state,
                effects: [
                    .sendToolResponse(
                        name: name,
                        callID: callID,
                        responseJSON: """
                            {"status":"error","error":\(jsonEscaped("The \(name) tool is not available on this desktop yet."))}
                            """
                    )
                ]
            )
        }
        let query = arguments?["query"] as? String ?? ""
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Transition(
                state: state,
                effects: [
                    .sendToolResponse(
                        name: name,
                        callID: callID,
                        responseJSON:
                            "{\"status\":\"error\",\"error\":\"web_search requires a non-empty query.\"}"
                    )
                ]
            )
        }
        return Transition(
            state: .thinking(context),
            effects: [
                .runSearch(runID: context.runID, callID: callID, query: query)
            ]
        )
    case "session_ended":
        return Transition(
            state: .ended(
                context,
                reason: value["reason"] as? String
            ),
            effects: [
                .stopAudio,
                .disconnect,
                .saveConversation(context.conversationRecord),
            ]
        )
    case "error":
        let error = value["error"] as? [String: Any] ?? value
        return Transition(
            state: .failed(
                context,
                message: error["message"] as? String
                    ?? "The live provider returned an error.",
                retryable: error["retryable"] as? Bool ?? false
            ),
            effects: [
                .stopAudio,
                .disconnect,
                .saveConversation(context.conversationRecord),
            ]
        )
    default:
        return Transition(state: state)
    }
}

private func jsonEscaped(_ value: String) -> String {
    guard
        let data = try? JSONSerialization.data(withJSONObject: [value]),
        let encoded = String(data: data, encoding: .utf8)
    else {
        return "\"\""
    }
    return String(encoded.dropFirst().dropLast())
}

extension LiveConversationMachine.Actors {
    public static func live(
        api: DesktopAPIClient,
        store: any ConversationStore,
        userID: String
    ) -> LiveConversationMachine.Actors {
        LiveConversationMachine.Actors(
            requestPermission: {
                guard await CameraPermission.requestMicrophone() else {
                    throw DesktopFeatureError(
                        "Microphone access is required for live conversations."
                    )
                }
            },
            createSession: { pending in
                let request: Components.Schemas.UserTransitionRequest =
                    .live_period_session_period_requested(
                        Components.Schemas.LiveSessionRequestedRequest(
                            _type: .live_period_session_period_requested,
                            payload: .init(
                                sdpOffer: nil,
                                excludedProviders: [
                                    .amazon_hyphen_nova_hyphen_sonic,
                                    .azure_hyphen_gpt_hyphen_live,
                                ],
                                context: pending.context,
                                requiresVideo: true
                            )
                        )
                    )
                let response = try await api.userTransition(
                    request,
                    userID: pending.userID
                )
                switch response {
                case let .live_period_session_period_created(value):
                    let session = value.payload
                    let transport: LiveConversationMachine.Transport
                    switch session.transport {
                    case let .relay_period_websocket(relay):
                        guard let url = URL(string: relay.url) else {
                            throw DesktopFeatureError("The live relay URL was invalid.")
                        }
                        transport = .relayWebSocket(url)
                    default:
                        transport = .unsupported
                    }
                    guard transport != .unsupported else {
                        throw DesktopFeatureError(
                            "The live provider did not return a supported desktop transport."
                        )
                    }
                    return LiveConversationMachine.LiveSession(
                        sessionID: session.sessionId,
                        provider: session.provider.rawValue,
                        transport: transport
                    )
                case let .live_period_session_period_failed(value):
                    throw DesktopFeatureError(value.payload.error.message)
                default:
                    throw DesktopFeatureError(
                        "The Agent Please service returned an unexpected live response."
                    )
                }
            },
            connect: { session, emit, runID in
                try LiveRelayConnection.connect(
                    session: session,
                    emit: emit,
                    runID: runID
                )
            },
            startAudio: { emit, runID in
                try await LiveAudioResource.start(
                    emit: emit,
                    runID: runID
                )
            },
            saveConversation: { record in
                try await store.save(record)
            },
            startVisual: { kind, emit, runID in
                try await LiveVisualCapture.start(
                    kind: kind,
                    emit: emit,
                    runID: runID
                )
            },
            search: { query in
                try await LiveWebSearch.search(query: query)
            },
            runComputerUse: { goal, inputs, confirm in
                let machine = ComputerUseMachine(
                    actors: .live(api: api, userID: userID)
                )
                let ownBundleID = Bundle.main.bundleIdentifier ?? ""
                let request = ComputerUseMachine.Request(
                    goal: goal,
                    inputs: inputs,
                    sourceBundleID: ownBundleID.isEmpty ? nil : ownBundleID,
                    allowedBundleIDs:
                        ownBundleID.isEmpty ? [] : [ownBundleID]
                )
                await machine.send(.start(request))
                for await state in machine.states {
                    switch state {
                    case let .completed(message):
                        return message
                    case let .failed(message):
                        throw DesktopFeatureError(message)
                    case let .escalated(reason):
                        throw DesktopFeatureError(reason)
                    case let .needsInput(question):
                        throw DesktopFeatureError(question)
                    case .stopped:
                        throw DesktopFeatureError(
                            "Computer use was stopped."
                        )
                    case let .confirming(run, pending):
                        let approved = await confirm(pending.risk)
                        await machine.send(
                            .confirmationResolved(
                                runID: run.request.id,
                                approved
                            )
                        )
                    default:
                        break
                    }
                }
                throw DesktopFeatureError(
                    "Computer use ended unexpectedly."
                )
            }
        )
    }
}

private enum CameraPermission {
    static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    static func requestCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }
}

private final class LiveRelayConnection: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let emit: @Sendable (LiveConversationMachine.Event) -> Void
    private let runID: String

    private init(
        task: URLSessionWebSocketTask,
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) {
        self.task = task
        self.emit = emit
        self.runID = runID
    }

    static func connect(
        session: LiveConversationMachine.LiveSession,
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) throws -> LiveConversationMachine.ConnectionHandle {
        guard case let .relayWebSocket(url) = session.transport else {
            throw DesktopFeatureError("The live session transport is not supported.")
        }
        var request = URLRequest(url: url)
        request.setValue(
            "computer_use",
            forHTTPHeaderField: "x-agent-please-live-capabilities"
        )
        let task = URLSession.shared.webSocketTask(with: request)
        let resource = LiveRelayConnection(
            task: task,
            emit: emit,
            runID: runID
        )
        task.resume()
        resource.receiveNext()
        emit(.transportOpened(runID: runID))
        return LiveConversationMachine.ConnectionHandle(
            sendAudio: { data in
                try await resource.sendJSON([
                    "type": "input_audio",
                    "audio": data.base64EncodedString(),
                ])
            },
            sendVideo: { data, mimeType in
                try await resource.sendJSON([
                    "type": "input_video",
                    "video": data.base64EncodedString(),
                    "mimeType": mimeType,
                ])
            },
            sendToolResponse: { name, callID, responseJSON in
                let responseData = Data(responseJSON.utf8)
                let response = (try? JSONSerialization.jsonObject(
                    with: responseData
                )) ?? ["status": "error"]
                try await resource.sendJSON([
                    "type": "tool_response",
                    "name": name,
                    "callId": callID,
                    "response": response,
                ])
            },
            close: {
                resource.close()
            }
        )
    }

    private func receiveNext() {
        task.receive { [weak self] result in
            guard let self else {
                return
            }
            switch result {
            case let .success(message):
                let data: Data?
                switch message {
                case let .string(text):
                    data = Data(text.utf8)
                case let .data(dataValue):
                    data = dataValue
                @unknown default:
                    data = nil
                }
                if let data {
                    self.emit(.relayFrame(runID: runID, data))
                }
                receiveNext()
            case .failure:
                self.emit(
                    .transportFailed(
                        runID: runID,
                        "The live relay connection closed."
                    )
                )
            }
        }
    }

    private func sendJSON(_ value: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        let text = String(decoding: data, as: UTF8.self)
        try await task.send(.string(text))
    }

    private func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

private final class LiveAudioResource: @unchecked Sendable {
    private final class PCMConverter: @unchecked Sendable {
        private let converter: AVAudioConverter
        private let outputFormat: AVAudioFormat

        init?(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) {
            guard let converter = AVAudioConverter(
                from: inputFormat,
                to: outputFormat
            ) else {
                return nil
            }
            self.converter = converter
            self.outputFormat = outputFormat
        }

        func convert(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            let ratio = outputFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount(
                Double(input.frameLength) * ratio
            ) + 1
            guard let output = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: capacity
            ) else {
                return nil
            }
            var didProvideInput = false
            var conversionError: NSError?
            converter.convert(
                to: output,
                error: &conversionError,
                withInputFrom: { _, outputStatus in
                    if didProvideInput {
                        outputStatus.pointee = .noDataNow
                        return nil
                    }
                    didProvideInput = true
                    outputStatus.pointee = .haveData
                    return input
                }
            )
            guard conversionError == nil, output.frameLength > 0 else {
                return nil
            }
            return output
        }
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let captureFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 24_000,
        channels: 1,
        interleaved: true
    )!
    private let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )!
    private var captureConverter: PCMConverter?
    private var playbackConverter: PCMConverter?
    private let emit: @Sendable (LiveConversationMachine.Event) -> Void
    private let runID: String

    private init(
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) {
        self.emit = emit
        self.runID = runID
    }

    static func start(
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) async throws -> LiveConversationMachine.AudioHandle {
        let resource = LiveAudioResource(
            emit: emit,
            runID: runID
        )
        try resource.startEngine()
        return LiveConversationMachine.AudioHandle(
            stopCapture: {
                resource.stopCapture()
            },
            play: { data in
                resource.play(data)
            },
            flush: { resource.flush() },
            stop: { resource.stop() }
        )
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        captureConverter = PCMConverter(
            from: inputFormat,
            to: captureFormat
        )
        guard captureConverter != nil else {
            throw DesktopFeatureError("The microphone format is not supported.")
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        playbackConverter = PCMConverter(
            from: captureFormat,
            to: playbackFormat
        )
        input.installTap(
            onBus: 0,
            bufferSize: 2_048,
            format: inputFormat
        ) { [weak self] buffer, _ in
            self?.capture(buffer)
        }
        try engine.start()
        player.play()
    }

    private func capture(_ buffer: AVAudioPCMBuffer) {
        guard
            let converted = captureConverter?.convert(buffer),
            let channel = converted.int16ChannelData?[0]
        else {
            return
        }
        let frameCount = Int(converted.frameLength)
        let data = Data(
            bytes: channel,
            count: frameCount * MemoryLayout<Int16>.size
        )
        emit(.audioCaptured(runID: runID, data))
    }

    private func play(_ data: Data) {
        guard let playbackConverter else {
            return
        }
        let frameCount = data.count / MemoryLayout<Int16>.size
        guard
            let input = AVAudioPCMBuffer(
                pcmFormat: captureFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
            )
        else {
            return
        }
        input.frameLength = AVAudioFrameCount(frameCount)
        data.withUnsafeBytes { bytes in
            guard
                let source = bytes.bindMemory(to: Int16.self).baseAddress,
                let destination = input.int16ChannelData?[0]
            else {
                return
            }
            destination.update(from: source, count: frameCount)
        }
        guard let output = playbackConverter.convert(input) else {
            return
        }
        player.scheduleBuffer(output)
    }

    private func flush() {
        player.stop()
        player.play()
    }

    private func stopCapture() {
        engine.inputNode.removeTap(onBus: 0)
    }

    private func stop() {
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
    }
}

private enum LiveVisualCapture {
    static func start(
        kind: LiveConversationMachine.VisualKind,
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) async throws -> LiveConversationMachine.VisualCaptureHandle {
        switch kind {
        case .camera:
            guard await CameraPermission.requestCamera() else {
                throw DesktopFeatureError(
                    "Camera access is required for visual context."
                )
            }
            let resource = CameraCaptureResource(
                emit: emit,
                runID: runID
            )
            try resource.start()
            return LiveConversationMachine.VisualCaptureHandle(kind: kind) {
                resource.stop()
            }
        case .screen:
            let resource = ScreenCaptureResource(
                emit: emit,
                runID: runID
            )
            try await resource.start()
            return LiveConversationMachine.VisualCaptureHandle(kind: kind) {
                Task {
                    await resource.stop()
                }
            }
        }
    }
}

private final class CameraCaptureResource: NSObject, AVCapturePhotoCaptureDelegate,
    @unchecked Sendable
{
    private let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let emit: @Sendable (LiveConversationMachine.Event) -> Void
    private let runID: String
    private var captureTask: Task<Void, Never>?

    init(
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) {
        self.emit = emit
        self.runID = runID
    }

    func start() throws {
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw DesktopFeatureError("No camera is available.")
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw DesktopFeatureError("The camera could not be configured.")
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        captureTask = Task {
            while !Task.isCancelled {
                output.capturePhoto(
                    with: AVCapturePhotoSettings(),
                    delegate: self
                )
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        captureTask?.cancel()
        captureTask = nil
        session.stopRunning()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            return
        }
        emit(
            .visualFrameCaptured(
                runID: runID,
                data,
                mimeType: "image/jpeg"
            )
        )
    }
}

private actor ScreenCaptureResource {
    private let emit: @Sendable (LiveConversationMachine.Event) -> Void
    private let runID: String
    private var captureTask: Task<Void, Never>?

    init(
        emit: @escaping @Sendable (LiveConversationMachine.Event) -> Void,
        runID: String
    ) {
        self.emit = emit
        self.runID = runID
    }

    func start() async throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw DesktopFeatureError("Screen recording access is required.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: true
        )
        guard let display = content.displays.first else {
            throw DesktopFeatureError("No display is available for screen sharing.")
        }
        let filter = SCContentFilter(
            display: display,
            excludingWindows: []
        )
        let configuration = SCStreamConfiguration()
        configuration.width = Int(display.width)
        configuration.height = Int(display.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        captureTask = Task {
            while !Task.isCancelled {
                do {
                    let image = try await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: configuration
                    )
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    if let data = bitmap.representation(
                        using: .jpeg,
                        properties: [.compressionFactor: 0.7]
                    ) {
                        emit(
                            .visualFrameCaptured(
                                runID: runID,
                                data,
                                mimeType: "image/jpeg"
                            )
                        )
                    }
                } catch {
                    emit(
                        .visualCaptureStarted(
                            runID: runID,
                            .screen,
                            .failure(DesktopFeatureError(error.localizedDescription))
                        )
                    )
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        captureTask?.cancel()
        captureTask = nil
    }
}

private enum LiveWebSearch {
    static func search(query: String) async throws -> String {
        struct SearchResult: Encodable {
            let title: String
            let url: String
            let snippet: String
        }
        let encoded = query.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? query
        let url = URL(
            string: "https://html.duckduckgo.com/html/?q=\(encoded)"
        )!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard
            let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode)
        else {
            throw DesktopFeatureError("Web search could not retrieve results.")
        }
        let html = String(decoding: data, as: UTF8.self)
        let linkPattern = #"<a rel="nofollow" class="result__a" href="([^"]+)">([^<]+)</a>"#
        let snippetPattern = #"<a class="result__snippet"[^>]*>(.*?)</a>"#
        let links = try NSRegularExpression(pattern: linkPattern)
        let snippets = try NSRegularExpression(pattern: snippetPattern)
        let range = NSRange(html.startIndex..., in: html)
        let snippetMatches = snippets.matches(in: html, range: range)
        let results = links.matches(in: html, range: range).prefix(5).enumerated()
            .map { index, match -> SearchResult in
                let url = Range(match.range(at: 1), in: html)
                    .map { String(html[$0]) } ?? ""
                let title = Range(match.range(at: 2), in: html)
                    .map { String(html[$0]) } ?? ""
                let snippet: String
                if index < snippetMatches.count,
                   let snippetRange = Range(
                       snippetMatches[index].range(at: 1),
                       in: html
                   )
                {
                    snippet = String(html[snippetRange])
                        .replacingOccurrences(of: "<b>", with: "")
                        .replacingOccurrences(of: "</b>", with: "")
                } else {
                    snippet = ""
                }
                return SearchResult(title: title, url: url, snippet: snippet)
            }
            .filter { !$0.title.isEmpty && !$0.url.isEmpty }
        guard !results.isEmpty else {
            throw DesktopFeatureError("Web search did not return readable results.")
        }
        let dataResult = try JSONEncoder().encode(results)
        return String(decoding: dataResult, as: UTF8.self)
    }
}