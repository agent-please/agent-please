#if os(iOS)
import ActivityKit
import AppIntents
import Foundation

public extension Notification.Name {
    static let agentPleaseEndRequested = Notification.Name(
        "com.atmzaiinformationtechnologyltd.agentplease.end-requested"
    )
}

public struct AgentPleaseActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var status: String
        public var isMuted: Bool
        public var isScreenSharing: Bool
        public var isCameraSharing: Bool
        public var endRequested: Bool

        public init(
            status: String,
            isMuted: Bool,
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

    public init() {}
}

@available(iOS 17.0, *)
public struct ToggleAgentPMuteIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Mute or unmute Agent P"
    public static let description = IntentDescription(
        "Toggle the microphone for your live conversation."
    )

    public init() {}

    public func perform() async throws -> some IntentResult {
        for activity in Activity<AgentPleaseActivityAttributes>.activities {
            var state = activity.content.state
            state.isMuted.toggle()
            await activity.update(
                ActivityContent(state: state, staleDate: nil)
            )
        }
        return .result()
    }
}

@available(iOS 17.0, *)
public struct EndAgentPConversationIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "End Agent P conversation"
    public static let description = IntentDescription(
        "End the current live conversation with Agent P."
    )

    public init() {}

    public func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(
            name: .agentPleaseEndRequested,
            object: nil
        )
        for activity in Activity<AgentPleaseActivityAttributes>.activities {
            var state = activity.content.state
            state.endRequested = true
            await activity.end(
                ActivityContent(state: state, staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
        return .result()
    }
}
#endif