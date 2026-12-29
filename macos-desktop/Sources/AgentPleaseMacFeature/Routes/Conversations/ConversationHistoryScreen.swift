import SwiftUI

@MainActor
@Observable
public final class ConversationHistoryController {
    public private(set) var state: ConversationHistoryMachine.State

    private let machine: ConversationHistoryMachine
    private var task: Task<Void, Never>?

    public init(machine: ConversationHistoryMachine) {
        self.machine = machine
        state = ConversationHistoryMachine.initialState
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
        Task {
            await machine.send(.appeared)
        }
    }

    public func send(_ event: ConversationHistoryMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct ConversationHistoryScreen: View {
    private let controller: ConversationHistoryController
    private let appMachine: MacAppMachine

    public init(
        controller: ConversationHistoryController,
        appMachine: MacAppMachine
    ) {
        self.controller = controller
        self.appMachine = appMachine
    }

    public var body: some View {
        Group {
            switch controller.state {
            case .loading:
                ProgressView("Loading conversations…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(_, message):
                ContentUnavailableView {
                    Label("Conversations unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        controller.send(.appeared)
                    }
                }
            case let .loadingConversation(conversations, _):
                ProgressView("Opening conversation…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { conversationList(conversations) }
            case let .deleting(conversations, _):
                ProgressView("Deleting conversation…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { conversationList(conversations) }
            case let .confirmingDelete(conversations, _):
                conversationList(conversations)
                    .alert("Delete this conversation?", isPresented: .constant(true)) {
                        Button("Cancel", role: .cancel) {
                            controller.send(.deleteCancelled)
                        }
                        Button("Delete", role: .destructive) {
                            controller.send(.deleteConfirmed)
                        }
                    } message: {
                        Text("This removes the transcript from this device.")
                    }
            case let .ready(conversations, selected, errorMessage):
                if let selected {
                    conversationDetail(selected)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        if let errorMessage {
                            Text(errorMessage)
                                .foregroundStyle(.red)
                        }
                        conversationList(conversations)
                    }
                }
            }
        }
        .navigationTitle("History")
    }

    @ViewBuilder
    private func conversationList(
        _ conversations: [ConversationSummary]
    ) -> some View {
        if conversations.isEmpty {
            ContentUnavailableView {
                Label("No conversations yet", systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text("Start a live conversation and it will appear here.")
            } actions: {
                Button("Start a conversation") {
                    appMachine.send(.destinationSelected(.live))
                }
            }
        } else {
            List(conversations) { conversation in
                HStack(spacing: 12) {
                    Button {
                        controller.send(.conversationRequested(conversation.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(conversation.title)
                                .font(.headline)
                            Text(
                                "\(Date(timeIntervalSince1970: Double(conversation.updatedAt) / 1000).formatted(date: .abbreviated, time: .shortened)) · \(conversation.messageCount) messages"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    Button("Delete", role: .destructive) {
                        controller.send(.deleteRequested(conversation.id))
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func conversationDetail(_ conversation: ConversationRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("Back to history") {
                    controller.send(.backRequested)
                }
                Button("Continue") {
                    appMachine.send(.destinationSelected(.live))
                }
                Spacer()
                Button("Delete", role: .destructive) {
                    controller.send(.deleteRequested(conversation.id))
                }
            }
            Text(conversation.title)
                .font(.largeTitle)
                .bold()
            Text(
                "\(Date(timeIntervalSince1970: Double(conversation.updatedAt) / 1000).formatted(date: .abbreviated, time: .shortened)) · \(conversation.messages.count) messages"
            )
            .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(conversation.messages.enumerated()), id: \.offset) {
                        _, message in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(
                                message.role == "user"
                                    ? "You"
                                    : message.role == "assistant"
                                        ? "Agent P"
                                        : message.role == "tool" ? "Tool" : "System"
                            )
                            .font(.headline)
                            Text(message.text)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
        .padding()
    }
}

#Preview("History") {
    let machine = ConversationHistoryMachine(
        state: .ready(
            conversations: [
                ConversationSummary(
                    id: "preview",
                    userID: "preview-user",
                    title: "Plan a quiet weekend",
                    provider: "vertex-gemini",
                    createdAt: 1_700_000_000_000,
                    updatedAt: 1_700_000_001_000,
                    messageCount: 2
                )
            ],
            selected: nil,
            errorMessage: nil
        ),
        actors: ConversationHistoryMachine.Actors(
            list: { [] },
            load: { _ in nil },
            delete: { _ in }
        )
    )
    return ConversationHistoryScreen(
        controller: ConversationHistoryController(machine: machine),
        appMachine: MacAppMachine()
    )
}
