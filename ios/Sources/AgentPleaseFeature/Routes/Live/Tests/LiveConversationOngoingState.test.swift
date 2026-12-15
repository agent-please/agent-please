import Foundation
import Testing
@testable import AgentPleaseFeature

@MainActor
struct LiveConversationOngoingStateTests {
    private func session(
        conversationID: String?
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

    @Test func activeStatesExposeTheirConversation() {
        let active = session(conversationID: "conversation-id")
        let states: [LiveConversationMachine.State] = [
            .connecting(active),
            .listening(active),
            .thinking(active),
            .speaking(active)
        ]

        for state in states {
            let machine = LiveConversationMachine(
                userID: "user-id",
                state: state
            )
            #expect(
                machine.currentConversationID == "conversation-id"
            )
        }
    }

    @Test func creatingSessionKeepsItsConversationIdentifier() {
        let request = LiveConversationMachine.SessionRequest(
            conversationID: "conversation-id"
        )
        let machine = LiveConversationMachine(
            userID: "user-id",
            state: .creatingSession(request)
        )

        #expect(machine.currentConversationID == "conversation-id")
    }

    @Test func endedAndIdleConversationsHaveNoCurrentIdentifier() {
        let ended = LiveConversationMachine(
            userID: "user-id",
            state: .ended(
                reason: "Ended by you.",
                session(conversationID: "conversation-id")
            )
        )
        let idle = LiveConversationMachine(userID: "user-id")

        #expect(ended.currentConversationID == nil)
        #expect(idle.currentConversationID == nil)
    }
}