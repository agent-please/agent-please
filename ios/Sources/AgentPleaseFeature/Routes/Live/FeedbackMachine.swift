import Foundation
import Observation

public nonisolated enum FeedbackKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case bug
    case feature
    case feedback

    public var displayName: String {
        switch self {
        case .bug:
            "Bug report"
        case .feature:
            "Feature request"
        case .feedback:
            "General feedback"
        }
    }

    public var label: String { displayName }
}

@MainActor
@Observable
public final class FeedbackMachine {
    public nonisolated static let toolName = "submit_feedback"
    public nonisolated static let toolDescription =
        "Send a bug report, feature request, or general feedback to the Agent Please team. Use only when the user explicitly asks to report a bug, request a feature, or give feedback. Collect a short title and a detailed description first, and classify the request as bug, feature, or feedback. The user will review and confirm the feedback before it is submitted. The feedback is posted as a public GitHub issue, so it must not include sensitive information."

    public nonisolated struct ToolCall: Equatable, Sendable {
        public let name: String
        public let callId: String
        public let contentId: String?
        public let kind: FeedbackKind
        public let title: String
        public let description: String

        public init(
            name: String,
            callId: String,
            contentId: String? = nil,
            kind: FeedbackKind,
            title: String,
            description: String
        ) {
            self.name = name
            self.callId = callId
            self.contentId = contentId
            self.kind = kind
            self.title = title
            self.description = description
        }
    }

    public nonisolated enum ToolResolution: Equatable, Sendable {
        case submitted(
            issueUrl: String,
            issueNumber: Int,
            kind: FeedbackKind,
            supportId: String
        )
        case cancelled
        case failed(message: String)
    }

    public nonisolated enum State: Equatable, Sendable {
        case closed
        case editing
        case submitting
        case submitted(
            issueUrl: String,
            issueNumber: Int,
            kind: FeedbackKind,
            supportId: String
        )
        case failed(message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case opened(
            kind: FeedbackKind,
            title: String,
            description: String,
            toolCall: ToolCall?
        )
        case kindChanged(FeedbackKind)
        case titleChanged(String)
        case descriptionChanged(String)
        case submitRequested
        case cancelRequested
        case dismissed
        case submitSucceeded(
            issueUrl: String,
            issueNumber: Int,
            kind: FeedbackKind,
            supportId: String
        )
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
        public var kind: FeedbackKind
        public var toolCall: ToolCall?

        public init(
            state: State = .closed,
            title: String = "",
            description: String = "",
            kind: FeedbackKind = .feedback,
            toolCall: ToolCall? = nil
        ) {
            self.state = state
            self.title = title
            self.description = description
            self.kind = kind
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
    public private(set) var kind: FeedbackKind = .feedback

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
                kind: kind,
                toolCall: toolCall
            ),
            on: event
        )
        state = transition.snapshot.state
        title = transition.snapshot.title
        description = transition.snapshot.description
        kind = transition.snapshot.kind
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
        case let .opened(kind, title, description, toolCall):
            next.state = .editing
            next.kind = kind
            next.title = title
            next.description = description
            next.toolCall = toolCall
        case let .kindChanged(value):
            switch snapshot.state {
            case .editing, .submitting, .failed:
                break
            default:
                return Transition(snapshot: snapshot)
            }
            next.kind = value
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
                        ? "Add a short title for your feedback."
                        : trimmedTitle.count > 200
                            ? "The title must be 200 characters or fewer."
                            : trimmedDescription.isEmpty
                                ? "Describe your feedback."
                                : "The description must be 20,000 characters or fewer."
                )
                return Transition(snapshot: next)
            }
            next.title = trimmedTitle
            next.description = trimmedDescription
            next.state = .submitting
            return Transition(snapshot: next, effect: .submit)
        case let .submitSucceeded(
            issueUrl,
            issueNumber,
            kind,
            supportId
        ):
            next.state = .submitted(
                issueUrl: issueUrl,
                issueNumber: issueNumber,
                kind: kind,
                supportId: supportId
            )
            next.kind = kind
            if let toolCall = snapshot.toolCall {
                return Transition(
                    snapshot: next,
                    effect: .resolve(
                        toolCall,
                        .submitted(
                            issueUrl: issueUrl,
                            issueNumber: issueNumber,
                            kind: kind,
                            supportId: supportId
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
            let kind = kind
            let title = title
            let description = description
            submitTask = Task { [userID, transport, appVersion] in
                do {
                    let result = try await transport.perform(
                        .feedbackSubmitted(
                            kind: kind,
                            title: title,
                            description: description,
                            platform: "ios",
                            appVersion: appVersion
                        ),
                        userID: userID
                    )
                    guard case let .feedbackSubmitted(
                        issueUrl,
                        issueNumber,
                        kind,
                        supportId
                    ) = result else {
                        throw AgentPleaseAPIError(
                            statusCode: 200,
                            body: nil,
                            message:
                                "The feedback response was invalid."
                        )
                    }
                    send(
                        .submitSucceeded(
                            issueUrl: issueUrl,
                            issueNumber: issueNumber,
                            kind: kind,
                            supportId: supportId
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