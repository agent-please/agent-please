import Foundation
import Observation
import Synchronization
import Testing
@testable import AgentPleaseFeature

@MainActor
struct LiveConversationCoordinatorTests {
    private func session(
        conversationID: String
    ) -> LiveConversationMachine.Session {
        LiveConversationMachine.Session(
            id: "session-id",
            provider: .vertexGemini,
            transport: .relayWebSocket(
                URL(string: "wss://live.example/session")!
            ),
            conversationID: conversationID
        )
    }

    private func machine(
        conversationID: String?
    ) -> LiveConversationMachine {
        let state: LiveConversationMachine.State
        if let conversationID {
            state = .listening(session(conversationID: conversationID))
        } else {
            state = .idle
        }
        return LiveConversationMachine(
            userID: "user-id",
            state: state
        )
    }

    @Test func openingWhileIdlePresentsANewConversation() {
        let coordinator = LiveConversationCoordinator(
            makeMachine: { _, _ in self.machine(conversationID: nil) }
        )

        let presentation = coordinator.send(
            .openRequested(userID: "user-id")
        )

        guard case let .ongoing(machine) = coordinator.state,
              let presentation else {
            Issue.record("Expected an ongoing presentation")
            return
        }
        #expect(presentation.machine === machine)
        guard case .conversation = presentation.destination else {
            Issue.record("Expected a plain conversation destination")
            return
        }
        coordinator.send(.machineStateChanged(machine: machine, state: .idle))
        #expect(coordinator.activeMachine === machine)
        let changes = Mutex(0)
        withObservationTracking {
            _ = coordinator.activeMachine
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        coordinator.send(.machineStateChanged(machine: machine, state: .requestingPermission))
        #expect(changes.withLock { $0 } == 0)
    }

    @Test func openingAnOngoingConversationReusesItsMachine() {
        let existing = machine(conversationID: "conversation-id")
        let coordinator = LiveConversationCoordinator(
            makeMachine: { _, _ in existing }
        )
        _ = coordinator.send(.openRequested(userID: "user-id"))

        let presentation = coordinator.send(
            .openRequested(userID: "user-id")
        )

        guard case let .ongoing(current) = coordinator.state else {
            Issue.record("Expected the ongoing conversation")
            return
        }
        #expect(current === existing)
        #expect(presentation?.machine === existing)
    }

    @Test func continuingADifferentConversationEndsTheOngoingOne() {
        let existing = machine(conversationID: "old-conversation")
        let replacement = machine(conversationID: "new-conversation")
        var machines = [existing, replacement]
        let coordinator = LiveConversationCoordinator(
            makeMachine: { _, _ in machines.removeFirst() }
        )
        _ = coordinator.send(.openRequested(userID: "user-id"))

        let presentation = coordinator.send(
            .continuationRequested(
                userID: "user-id",
                conversation: SavedConversation(
                    id: "new-conversation", userID: "user-id", provider: .vertexGemini,
                    createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
                    messages: [.init(role: .user, text: "Earlier context")]
                )
            )
        )

        guard case let .ongoing(current) = coordinator.state,
              let presentation else {
            Issue.record("Expected the replacement conversation")
            return
        }
        #expect(current !== existing)
        #expect(presentation.machine === current)
        guard case let .continuation(_, context) =
            presentation.destination else {
            Issue.record("Expected a continuation destination")
            return
        }
        #expect(context.contains("Earlier context"))
        guard case .ended = existing.state else {
            Issue.record("Expected the previous conversation to end")
            return
        }
    }

    @Test func continuingTheSameConversationReusesIt() {
        let existing = machine(conversationID: "conversation-id")
        let coordinator = LiveConversationCoordinator(
            makeMachine: { _, _ in existing }
        )
        _ = coordinator.send(.openRequested(userID: "user-id"))

        let presentation = coordinator.send(
            .continuationRequested(
                userID: "user-id",
                conversation: SavedConversation(
                    id: "conversation-id", userID: "user-id", provider: .vertexGemini,
                    createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
                    messages: [.init(role: .user, text: "Earlier context")]
                )
            )
        )

        guard case let .ongoing(current) = coordinator.state else {
            Issue.record("Expected the ongoing conversation")
            return
        }
        #expect(current === existing)
        #expect(presentation?.machine === existing)
        guard case .conversation = presentation?.destination else {
            Issue.record("Expected the ongoing UI to be reused")
            return
        }
    }

    @Test func machineStateChangesMoveTheCoordinatorToEnded() {
        let existing = machine(conversationID: "conversation-id")
        let coordinator = LiveConversationCoordinator(
            makeMachine: { _, _ in existing }
        )
        _ = coordinator.send(.openRequested(userID: "user-id"))

        _ = coordinator.send(
            .machineStateChanged(
                machine: existing,
                state: .ended(reason: "Ended by you.", nil)
            )
        )

        guard case .ended = coordinator.state else {
            Issue.record("Expected the coordinator to retain the ended UI")
            return
        }
        #expect(coordinator.ongoingConversationID == nil)

        _ = coordinator.send(.dismissed)
        guard case .idle = coordinator.state else {
            Issue.record("Expected dismissal to clear the ended UI")
            return
        }
    }
}