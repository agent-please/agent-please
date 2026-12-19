import SwiftUI

public struct HomeScreen: View {
    private let machine: HomeMachine
    private let onStartLiveConversation: @MainActor (String) -> Void
    private let onShowAllConversations: @MainActor () -> Void
    private let onOpenConversation: @MainActor (
        String,
        SavedConversation
    ) -> Void
    private let onSignedOut: @MainActor () -> Void
    private let onOpenBilling: @MainActor (String) -> Void

    @State private var historyMachine: ConversationHistoryMachine?
    @State private var billingMachine: BillingMachine?

    public init(
        machine: HomeMachine,
        onStartLiveConversation: @escaping @MainActor (String) -> Void = { _ in },
        onShowAllConversations: @escaping @MainActor () -> Void = {},
        onOpenConversation: @escaping @MainActor (
            String,
            SavedConversation
        ) -> Void = { _, _ in },
        onSignedOut: @escaping @MainActor () -> Void = {},
        onOpenBilling: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.machine = machine
        self.onStartLiveConversation = onStartLiveConversation
        self.onShowAllConversations = onShowAllConversations
        self.onOpenConversation = onOpenConversation
        self.onSignedOut = onSignedOut
        self.onOpenBilling = onOpenBilling
    }

    private var trailingToolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                AgentPFace(
                    isSpeaking: false,
                    size: 72
                )

                stateContent
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .background { BrandTheme.pageBackground.ignoresSafeArea() }
        .navigationTitle("")
        .toolbar(content: {
            ToolbarItem(placement: trailingToolbarPlacement) {
                if let billingMachine {
                    Button {
                        if case let .signedIn(user) = machine.state {
                            onOpenBilling(user.id)
                        }
                    } label: {
                        switch billingMachine.state {
                        case let .ready(wallet, _),
                             let .purchasing(wallet, _, _),
                             let .restoring(wallet, _),
                             let .pending(wallet, _, _):
                            Text("Credits: \(wallet.availableCredits)")
                        case let .failed(wallet, _, _):
                            Text(
                                "Credits: "
                                    + (wallet?.availableCredits
                                        .description ?? "—")
                            )
                        case .idle, .loading:
                            Text("Credits: —")
                        }
                    }
                }
            }
        })
        .safeAreaInset(edge: .bottom, alignment: .trailing) {
            if let user = actionUser {
                CompactActionButton(
                    "Talk",
                    systemImage: "mic.fill",
                    accessibilityLabel: "Start live conversation",
                    role: .primary
                ) {
                    onStartLiveConversation(user.id)
                }
                .padding(.trailing, 16)
                .padding(.bottom, 8)
            }
        }
        .onChange(of: machine.state) { _, state in
            if state == .signedOut {
                onSignedOut()
            }
        }
    }

    private var actionUser: PasskeyUser? {
        switch machine.state {
        case let .signedIn(user):
            user
        case let .failed(user, _):
            user
        case .signingOut, .signedOut:
            nil
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch machine.state {
        case let .signedIn(user):
            signedInContent(user)
        case .signingOut:
            ProgressView("Signing out…")
        case let .failed(user, message):
            VStack(spacing: 8) {
                signedInContent(user)
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(BrandTheme.errorText)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(BrandTheme.errorBackground)
                    .clipShape(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
            }
        case .signedOut:
            ProgressView()
        }
    }

    private func signedInContent(_ user: PasskeyUser) -> some View {
        VStack(spacing: 16) {
            Text("Welcome, \(user.displayName)")
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            recentConversationsSection(user)
        }
        .task(id: user.id) {
            if historyMachine?.userID != user.id {
                historyMachine = ConversationHistoryMachine(
                    userID: user.id
                )
            }
            historyMachine?.send(.appeared)
        }
        .task(id: user.id) {
            let machine = BillingMachine(
                actors: .live(userID: user.id)
            )
            billingMachine = machine
            machine.send(.appeared)
        }
        .onAppear {
            billingMachine?.send(.appeared)
        }
    }

    @ViewBuilder
    private func recentConversationsSection(
        _ user: PasskeyUser
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent conversations")
                    .font(.headline)
                    .foregroundStyle(BrandTheme.primaryText)
                Spacer()
                Button("See all") {
                    onShowAllConversations()
                }
                .font(.subheadline)
            }

            switch historyMachine?.state {
            case .none, .some(.loading):
                ProgressView()
                    .frame(maxWidth: .infinity)
            case let .some(.failed(message)):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(BrandTheme.secondaryText)
            case let .some(.ready(conversations)):
                if conversations.isEmpty {
                    Text(
                        "Your saved conversations will appear here."
                    )
                    .font(.footnote)
                    .foregroundStyle(BrandTheme.secondaryText)
                } else {
                    ForEach(conversations.prefix(3)) { conversation in
                        Button {
                            onOpenConversation(
                                user.id,
                                conversation
                            )
                        } label: {
                            HStack {
                                VStack(
                                    alignment: .leading,
                                    spacing: 2
                                ) {
                                    Text(conversation.title)
                                        .foregroundStyle(
                                            BrandTheme.primaryText
                                        )
                                    Text(
                                        conversation.updatedAt
                                            .formatted(
                                                date: .abbreviated,
                                                time: .shortened
                                            )
                                    )
                                    .font(.caption)
                                    .foregroundStyle(
                                        BrandTheme.secondaryText
                                    )
                                }
                                Spacer()
                                Image(
                                    systemName: "chevron.right"
                                )
                                .foregroundStyle(
                                    BrandTheme.secondaryText
                                )
                            }
                            .padding(12)
                            .background(BrandTheme.cardBackground)
                            .clipShape(
                                RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Signed in") {
    HomeScreen(
        machine: HomeMachine(
            state: .signedIn(
                PasskeyUser(
                    id: "preview-user",
                    name: "user-preview-user",
                    displayName: "Agent Please user"
                )
            ),
            actors: HomeMachine.Actors(endSession: {})
        )
    )
}

#Preview("Signing out") {
    HomeScreen(
        machine: HomeMachine(
            state: .signingOut(
                PasskeyUser(
                    id: "preview-user",
                    name: "user-preview-user",
                    displayName: "Agent Please user"
                )
            ),
            actors: HomeMachine.Actors(endSession: {})
        )
    )
}

#Preview("Failed") {
    HomeScreen(
        machine: HomeMachine(
            state: .failed(
                PasskeyUser(
                    id: "preview-user",
                    name: "user-preview-user",
                    displayName: "Agent Please user"
                ),
                "The session could not be ended."
            ),
            actors: HomeMachine.Actors(endSession: {})
        )
    )
}