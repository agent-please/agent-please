import Foundation
import Observation

@MainActor
@Observable
public final class BugReportMachine {
    public nonisolated struct ToolCall: Equatable, Sendable {
        public let name: String
        public let callId: String
        public let contentId: String?
        public let title: String
        public let description: String

        public init(
            name: String,
            callId: String,
            contentId: String? = nil,
            title: String,
            description: String
        ) {
            self.name = name
            self.callId = callId
            self.contentId = contentId
            self.title = title
            self.description = description
        }
    }

    public nonisolated enum ToolResolution: Equatable, Sendable {
        case submitted(issueUrl: String, issueNumber: Int)
        case cancelled
        case failed(message: String)
    }

    public nonisolated enum State: Equatable, Sendable {
        case closed
        case editing
        case submitting
        case submitted(issueUrl: String, issueNumber: Int)
        case failed(message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case opened(title: String, description: String, toolCall: ToolCall?)
        case titleChanged(String)
        case descriptionChanged(String)
        case submitRequested
        case cancelRequested
        case dismissed
        case submitSucceeded(issueUrl: String, issueNumber: Int)
        case submitFailed(message: String)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case submit
        case resolve(ToolCall, ToolResolution)
    }

    public nonisolated struct Snapshot: Equatable, Sendable {
        public var state: State
        public var title: String
        public var description: String
        public var toolCall: ToolCall?

        public init(
            state: State = .closed,
            title: String = "",
            description: String = "",
            toolCall: ToolCall? = nil
        ) {
            self.state = state
            self.title = title
            self.description = description
            self.toolCall = toolCall
        }
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let snapshot: Snapshot
        public let effect: Effect?

        public init(snapshot: Snapshot, effect: Effect? = nil) {
            self.snapshot = snapshot
            self.effect = effect
        }
    }

    public private(set) var state: State = .closed
    public private(set) var title = ""
    public private(set) var description = ""

    private let userID: String
    private let transport: TransitionTransport
    private let appVersion: String?
    private let onResolved:
        @MainActor (ToolCall, ToolResolution) -> Void
    private var toolCall: ToolCall?
    private var submitTask: Task<Void, Never>?

    public init(
        userID: String,
        transport: TransitionTransport = TransitionTransportMachine(),
        appVersion: String? = Bundle.main.infoDictionary?[
            "CFBundleShortVersionString"
        ] as? String,
        onResolved: @escaping @MainActor (
            ToolCall,
            ToolResolution
        ) -> Void = { _, _ in }
    ) {
        self.userID = userID
        self.transport = transport
        self.appVersion = appVersion
        self.onResolved = onResolved
    }

    public func send(_ event: Event) {
        let transition = Self.transition(
            from: Snapshot(
                state: state,
                title: title,
                description: description,
                toolCall: toolCall
            ),
            on: event
        )
        state = transition.snapshot.state
        title = transition.snapshot.title
        description = transition.snapshot.description
        toolCall = transition.snapshot.toolCall
        if let effect = transition.effect {
            run(effect)
        }
    }

    public static func transition(
        from snapshot: Snapshot,
        on event: Event
    ) -> Transition {
        var next = snapshot
        switch event {
        case let .opened(title, description, toolCall):
            next.state = .editing
            next.title = title
            next.description = description
            next.toolCall = toolCall
        case let .titleChanged(value):
            guard snapshot.state == .editing || snapshot.state == .submitting
            else {
                return Transition(snapshot: snapshot)
            }
            next.title = value
        case let .descriptionChanged(value):
            guard snapshot.state == .editing || snapshot.state == .submitting
            else {
                return Transition(snapshot: snapshot)
            }
            next.description = value
        case .submitRequested:
            let canSubmit: Bool
            switch snapshot.state {
            case .editing, .failed:
                canSubmit = true
            default:
                canSubmit = false
            }
            guard canSubmit else {
                return Transition(snapshot: snapshot)
            }
            let trimmedTitle = snapshot.title.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            let trimmedDescription = snapshot.description.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard !trimmedTitle.isEmpty,
                  trimmedTitle.count <= 200,
                  !trimmedDescription.isEmpty,
                  trimmedDescription.count <= 20_000
            else {
                next.state = .failed(
                    message: trimmedTitle.isEmpty
                        ? "Add a short title for the bug."
                        : trimmedTitle.count > 200
                            ? "The title must be 200 characters or fewer."
                            : trimmedDescription.isEmpty
                                ? "Describe what happened."
                                : "The description must be 20,000 characters or fewer."
                )
                return Transition(snapshot: next)
            }
            next.title = trimmedTitle
            next.description = trimmedDescription
            next.state = .submitting
            return Transition(snapshot: next, effect: .submit)
        case let .submitSucceeded(issueUrl, issueNumber):
            next.state = .submitted(
                issueUrl: issueUrl,
                issueNumber: issueNumber
            )
            if let toolCall = snapshot.toolCall {
                return Transition(
                    snapshot: next,
                    effect: .resolve(
                        toolCall,
                        .submitted(
                            issueUrl: issueUrl,
                            issueNumber: issueNumber
                        )
                    )
                )
            }
        case let .submitFailed(message):
            next.state = .failed(message: message)
            next.toolCall = nil
            if let toolCall = snapshot.toolCall {
                return Transition(
                    snapshot: next,
                    effect: .resolve(
                        toolCall,
                        .failed(message: message)
                    )
                )
            }
        case .cancelRequested:
            next.state = .closed
            next.toolCall = nil
            if let toolCall = snapshot.toolCall {
                return Transition(
                    snapshot: next,
                    effect: .resolve(toolCall, .cancelled)
                )
            }
        case .dismissed:
            next.state = .closed
        }
        return Transition(snapshot: next)
    }

    private func run(_ effect: Effect) {
        switch effect {
        case .submit:
            submitTask?.cancel()
            let title = title
            let description = description
            submitTask = Task { [userID, transport, appVersion] in
                do {
                    let result = try await transport.perform(
                        .bugReportSubmitted(
                            title: title,
                            description: description,
                            platform: "ios",
                            appVersion: appVersion
                        ),
                        userID: userID
                    )
                    guard case let .bugReportSubmitted(
                        issueUrl,
                        issueNumber
                    ) = result else {
                        throw AgentPleaseAPIError(
                            statusCode: 200,
                            body: nil,
                            message:
                                "The bug report response was invalid."
                        )
                    }
                    send(
                        .submitSucceeded(
                            issueUrl: issueUrl,
                            issueNumber: issueNumber
                        )
                    )
                } catch {
                    send(
                        .submitFailed(
                            message: error.localizedDescription
                        )
                    )
                }
            }
        case let .resolve(toolCall, resolution):
            onResolved(toolCall, resolution)
        }
    }
}