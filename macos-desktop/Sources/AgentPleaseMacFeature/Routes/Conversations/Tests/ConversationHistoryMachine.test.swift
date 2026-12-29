import Foundation
import SwiftData
import Testing

@testable import AgentPleaseMacFeature

private func conversation(id: String, updatedAt: Int64 = 2_000) -> ConversationRecord {
    ConversationRecord(
        id: id,
        userID: "user-1",
        provider: "vertex-gemini",
        createdAt: 1_000,
        updatedAt: updatedAt,
        messages: [
            ConversationMessage(role: "user", text: "Plan a quiet weekend"),
            ConversationMessage(role: "assistant", text: "Here is a calm two-day plan."),
        ]
    )
}

@Test
func historyLoadingOpensAConversationAndReturnsToTheList() {
    let machine = ConversationHistoryMachine(
        actors: ConversationHistoryMachine.Actors(
            list: { [] },
            load: { _ in nil },
            delete: { _ in }
        )
    )
    let expected = conversation(id: "conversation-1")
    let loaded = ConversationHistoryMachine.transition(
        from: .loading(conversations: []),
        on: .conversationsLoaded(.success([expected.summary]))
    )
    #expect(loaded.state == .ready(
        conversations: [expected.summary],
        selected: nil,
        errorMessage: nil
    ))

    let opening = ConversationHistoryMachine.transition(
        from: loaded.state,
        on: .conversationRequested("conversation-1")
    )
    #expect(opening.effects == [.loadConversation("conversation-1")])

    let opened = ConversationHistoryMachine.transition(
        from: opening.state,
        on: .conversationLoaded(.success(expected))
    )
    guard case let .ready(_, selected, _) = opened.state else {
        Issue.record("Expected an open conversation")
        return
    }
    #expect(selected == expected)

    let back = ConversationHistoryMachine.transition(
        from: opened.state,
        on: .backRequested
    )
    guard case let .ready(_, selected, _) = back.state else {
        Issue.record("Expected the history list")
        return
    }
    #expect(selected == nil)
    _ = machine
}

@Test
func historyRefreshesFromReadyAfterStorageChanges() {
    let refresh = ConversationHistoryMachine.transition(
        from: .ready(
            conversations: [],
            selected: nil,
            errorMessage: nil
        ),
        on: .refreshRequested
    )
    #expect(refresh.state == .loading(conversations: []))
    #expect(refresh.effects == [.loadConversations])
}

@Test
func historyDeletionRequiresConfirmation() {
    let initial = ConversationHistoryMachine.State.ready(
        conversations: [conversation(id: "conversation-1").summary],
        selected: nil,
        errorMessage: nil
    )
    let confirming = ConversationHistoryMachine.transition(
        from: initial,
        on: .deleteRequested("conversation-1")
    )
    guard case let .confirmingDelete(_, conversationID) = confirming.state else {
        Issue.record("Expected delete confirmation")
        return
    }
    #expect(conversationID == "conversation-1")
    #expect(confirming.effects.isEmpty)

    let deleting = ConversationHistoryMachine.transition(
        from: confirming.state,
        on: .deleteConfirmed
    )
    #expect(deleting.effects == [.deleteConversation("conversation-1")])

    let deleted = ConversationHistoryMachine.transition(
        from: deleting.state,
        on: .deleteCompleted(.success("conversation-1"))
    )
    guard case let .ready(conversations, _, _) = deleted.state else {
        Issue.record("Expected the updated history list")
        return
    }
    #expect(conversations.isEmpty)
}

@Test
func swiftDataStorePersistsTranscriptsAndDeletion() async throws {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try ModelContainer(
        for: StoredConversation.self,
        StoredConversationMessage.self,
        configurations: configuration
    )
    let store = SwiftDataConversationStore(container: container)
    let record = conversation(id: "conversation-1")

    try await store.save(record)
    #expect(try await store.list(userID: "user-1") == [record.summary])
    #expect(try await store.load(userID: "user-1", conversationID: record.id) == record)

    try await store.delete(userID: "user-1", conversationID: record.id)
    #expect(try await store.load(userID: "user-1", conversationID: record.id) == nil)
    #expect(try await store.list(userID: "user-1").isEmpty)
}
