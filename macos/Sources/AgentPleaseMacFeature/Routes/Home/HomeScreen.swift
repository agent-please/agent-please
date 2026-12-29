import SwiftUI

public struct HomeScreen: View {
    private let user: DesktopAuthUser
    private let conversationController: ConversationHistoryController
    private let billingController: BillingController
    private let appMachine: MacAppMachine

    public init(
        user: DesktopAuthUser,
        conversationController: ConversationHistoryController,
        billingController: BillingController,
        appMachine: MacAppMachine
    ) {
        self.user = user
        self.conversationController = conversationController
        self.billingController = billingController
        self.appMachine = appMachine
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome, \(user.displayName)")
                        .font(.largeTitle)
                        .bold()
                    Text("Start a conversation or pick up where you left off.")
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Available balance")
                        .font(.headline)
                    switch billingController.state {
                    case let .ready(data):
                        Text("\(data.wallet.availableCredits) credits")
                            .font(.system(size: 32, weight: .bold))
                    case let .loading(previous: .some(data)):
                        Text("\(data.wallet.availableCredits) credits")
                            .font(.system(size: 32, weight: .bold))
                    case let .failed(previous: .some(data), _):
                        Text("\(data.wallet.availableCredits) credits")
                            .font(.system(size: 32, weight: .bold))
                    case let .failed(_, message):
                        Text(message)
                            .foregroundStyle(.red)
                    case .idle, .loading(previous: nil):
                        ProgressView()
                    }
                    HStack {
                        Button("Billing") {
                            appMachine.send(.destinationSelected(.billing))
                        }
                        Button("Refresh") {
                            billingController.send(.refreshRequested)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))

                HStack(spacing: 12) {
                    Button("Start live conversation") {
                        appMachine.send(.destinationSelected(.live))
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Conversation history") {
                        appMachine.send(.destinationSelected(.history))
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Recent conversations")
                        .font(.title2)
                        .bold()
                    switch conversationController.state {
                    case .loading:
                        ProgressView("Loading conversations…")
                    case let .failed(_, message):
                        Text(message)
                            .foregroundStyle(.red)
                        Button("Try Again") {
                            conversationController.send(.appeared)
                        }
                    case let .ready(conversations, _, _):
                        if conversations.isEmpty {
                            Text(
                                "Your conversations will appear here after your first live session."
                            )
                            .foregroundStyle(.secondary)
                        } else {
                            ForEach(conversations.prefix(4)) { conversation in
                                Button {
                                    conversationController.send(
                                        .conversationRequested(conversation.id)
                                    )
                                    appMachine.send(.destinationSelected(.history))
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
                            }
                        }
                    case .loadingConversation, .confirmingDelete, .deleting:
                        ProgressView()
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Home")
    }
}

#Preview("Home") {
    let conversationMachine = ConversationHistoryMachine(
        state: .ready(conversations: [], selected: nil, errorMessage: nil),
        actors: ConversationHistoryMachine.Actors(
            list: { [] },
            load: { _ in nil },
            delete: { _ in }
        )
    )
    let billingMachine = BillingMachine(
        actors: BillingMachine.Actors {
            BillingMachine.Data(
                wallet: BillingMachine.Wallet(
                    availableCredits: 12,
                    starterCredits: 10,
                    starterGrantedAt: 1_700_000_000_000,
                    updatedAt: 1_700_000_001_000
                ),
                purchases: [],
                sessions: []
            )
        }
    )
    return HomeScreen(
        user: DesktopAuthUser(
            id: "preview-user",
            name: "ada@example.com",
            displayName: "Ada Lovelace"
        ),
        conversationController: ConversationHistoryController(
            machine: conversationMachine
        ),
        billingController: BillingController(machine: billingMachine),
        appMachine: MacAppMachine()
    )
}
