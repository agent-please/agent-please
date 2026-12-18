import Foundation

public struct LiveActivityMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case active
        case ending
        case ended
    }

    public struct Content: Equatable, Sendable {
        public var status: String
        public var isMuted: Bool
        public var isScreenSharing: Bool
        public var isCameraSharing: Bool
        public var endRequested: Bool

        public init(
            status: String = "Starting…",
            isMuted: Bool = false,
            isScreenSharing: Bool = false,
            isCameraSharing: Bool = false,
            endRequested: Bool = false
        ) {
            self.status = status
            self.isMuted = isMuted
            self.isScreenSharing = isScreenSharing
            self.isCameraSharing = isCameraSharing
            self.endRequested = endRequested
        }
    }

    public enum Event: Equatable, Sendable {
        case statusUpdated(status: String, isMuted: Bool)
        case visualUpdated(
            isScreenSharing: Bool,
            isCameraSharing: Bool
        )
        case activityStarted
        case activityStartFailed
        case endRequested
        case activityEnded
    }

    public enum Effect: Equatable, Sendable {
        case requestActivity
        case updateActivity
        case endActivity
        case notifyEndRequested
    }

    public struct Transition: Equatable, Sendable {
        public let state: State
        public let content: Content
        public let effects: [Effect]

        public init(
            state: State,
            content: Content,
            effects: [Effect]
        ) {
            self.state = state
            self.content = content
            self.effects = effects
        }
    }

    public private(set) var state: State
    public private(set) var content: Content

    public init(
        state: State = .idle,
        content: Content = Content()
    ) {
        self.state = state
        self.content = content
    }

    public mutating func transition(_ event: Event) -> [Effect] {
        let transition = Self.transition(
            from: state,
            content: content,
            on: event
        )
        state = transition.state
        content = transition.content
        return transition.effects
    }

    public static func transition(
        from state: State,
        content: Content,
        on event: Event
    ) -> Transition {
        switch event {
        case let .statusUpdated(status, isMuted):
            switch state {
            case .ending, .ended:
                return Transition(state: state, content: content, effects: [])
            case .idle:
                var nextContent = content
                nextContent.status = status
                nextContent.isMuted = isMuted
                nextContent.endRequested = false
                return Transition(
                    state: .idle,
                    content: nextContent,
                    effects: [.requestActivity]
                )
            case .active:
                guard content.status != status
                    || content.isMuted != isMuted
                    || content.endRequested
                else {
                    return Transition(
                        state: state,
                        content: content,
                        effects: []
                    )
                }
                var nextContent = content
                nextContent.status = status
                nextContent.isMuted = isMuted
                nextContent.endRequested = false
                return Transition(
                    state: .active,
                    content: nextContent,
                    effects: [.updateActivity]
                )
            }

        case let .visualUpdated(isScreenSharing, isCameraSharing):
            switch state {
            case .ending, .ended:
                return Transition(state: state, content: content, effects: [])
            case .idle:
                var nextContent = content
                nextContent.isScreenSharing = isScreenSharing
                nextContent.isCameraSharing = isCameraSharing
                return Transition(
                    state: .idle,
                    content: nextContent,
                    effects: []
                )
            case .active:
                guard content.isScreenSharing != isScreenSharing
                    || content.isCameraSharing != isCameraSharing
                else {
                    return Transition(
                        state: state,
                        content: content,
                        effects: []
                    )
                }
                var nextContent = content
                nextContent.isScreenSharing = isScreenSharing
                nextContent.isCameraSharing = isCameraSharing
                return Transition(
                    state: .active,
                    content: nextContent,
                    effects: [.updateActivity]
                )
            }

        case .activityStarted:
            switch state {
            case .idle:
                return Transition(
                    state: .active,
                    content: content,
                    effects: []
                )
            case .active:
                return Transition(
                    state: .active,
                    content: content,
                    effects: []
                )
            case .ending, .ended:
                return Transition(
                    state: .ended,
                    content: content,
                    effects: [.endActivity]
                )
            }

        case .activityStartFailed:
            switch state {
            case .idle:
                return Transition(
                    state: .idle,
                    content: content,
                    effects: []
                )
            case .active, .ending, .ended:
                return Transition(state: state, content: content, effects: [])
            }

        case .endRequested:
            switch state {
            case .ending, .ended:
                return Transition(state: state, content: content, effects: [])
            case .idle, .active:
                var nextContent = content
                nextContent.endRequested = true
                return Transition(
                    state: .ending,
                    content: nextContent,
                    effects: [.notifyEndRequested, .endActivity]
                )
            }

        case .activityEnded:
            return Transition(
                state: .ended,
                content: content,
                effects: []
            )
        }
    }
}