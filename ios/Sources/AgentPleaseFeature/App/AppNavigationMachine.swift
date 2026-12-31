import Foundation
import Observation

@MainActor
@Observable
public final class AppNavigationMachine {
    public nonisolated enum Tab: String, CaseIterable, Hashable, Sendable {
        case home
        case conversations
        case devices
        case settings
    }

    public nonisolated enum Destination: Hashable, Sendable {
        case liveConversation(userID: String)
        case liveConversationContinuation(
            userID: String,
            context: String
        )
        case conversationDetail(
            userID: String,
            conversation: SavedConversation
        )
        case billing(userID: String)
        case deviceEnrollment(userID: String)
        case remoteDevice(userID: String, device: DaemonDevice)
    }

    public nonisolated enum State: Equatable, Sendable {
        case inactive
        case active(selectedTab: Tab, path: [Destination])
    }

    public nonisolated enum Event: Sendable {
        case sessionStarted
        case sessionEnded
        case tabSelected(Tab)
        case liveConversationRequested(userID: String)
        case liveConversationContinuationRequested(
            userID: String,
            context: String
        )
        case conversationDetailRequested(
            userID: String,
            conversation: SavedConversation
        )
        case billingRequested(userID: String)
        case deviceEnrollmentRequested(userID: String)
        case remoteDeviceRequested(userID: String, device: DaemonDevice)
        case backRequested
        case pathChanged([Destination])
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State

        public init(state: State) {
            self.state = state
        }
    }

    public private(set) var state: State

    public init(state: State = .inactive) {
        self.state = state
    }

    public var path: [Destination] {
        if case let .active(_, path) = state {
            return path
        }
        return []
    }

    public var selectedTab: Tab {
        if case let .active(selectedTab, _) = state {
            return selectedTab
        }
        return .home
    }

    public func send(_ event: Event) {
        state = Self.transition(from: state, on: event).state
    }

    public static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.inactive, .sessionStarted),
             (.active, .sessionStarted):
            Transition(state: .active(selectedTab: .home, path: []))
        case (.active, .sessionEnded),
             (.inactive, .sessionEnded):
            Transition(state: .inactive)
        case (.active, .tabSelected(let tab)):
            Transition(
                state: .active(selectedTab: tab, path: [])
            )
        case let (.active(selectedTab, path),
                  .liveConversationRequested(userID)):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path + [.liveConversation(userID: userID)]
                )
            )
        case let (.active(selectedTab, path),
                  .liveConversationContinuationRequested(
                      userID,
                      context
                  )):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path + [
                        .liveConversationContinuation(
                            userID: userID,
                            context: context
                        )
                    ]
                )
            )
        case let (.active(selectedTab, path),
                  .conversationDetailRequested(userID, conversation)):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path + [
                        .conversationDetail(
                            userID: userID,
                            conversation: conversation
                        )
                    ]
                )
            )
        case let (.active(selectedTab, path),
                  .billingRequested(userID)):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path + [.billing(userID: userID)]
                )
            )
        case let (.active(selectedTab, path),
                  .deviceEnrollmentRequested(userID)):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path + [.deviceEnrollment(userID: userID)]
                )
            )
        case let (.active(selectedTab, path),
                  .remoteDeviceRequested(userID, device)):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path + [
                        .remoteDevice(userID: userID, device: device)
                    ]
                )
            )
        case let (.active(selectedTab, path), .backRequested):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: Array(path.dropLast())
                )
            )
        case let (.active(selectedTab, _), .pathChanged(path)):
            Transition(
                state: .active(
                    selectedTab: selectedTab,
                    path: path
                )
            )
        default:
            Transition(state: state)
        }
    }
}