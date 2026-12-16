import SwiftUI

public struct AgentPleaseRootView: View {
    @State private var authMachine: AuthMachine
    @State private var homeMachine: HomeMachine?
    @State private var navigationMachine: AppNavigationMachine
    @State private var appUpdateMachine: AppUpdateMachine
    @State private var liveConversationCoordinator =
        LiveConversationCoordinator()

    public init(
        authMachine: AuthMachine = AuthMachine(),
        homeMachine: HomeMachine? = nil,
        appUpdateMachine: AppUpdateMachine? = nil
    ) {
        _authMachine = State(initialValue: authMachine)
        _appUpdateMachine = State(
            initialValue: appUpdateMachine ?? AppUpdateMachine(
                currentVersion: AppUpdateMachine.installedVersion,
                actors: .live()
            )
        )
        if let homeMachine {
            _homeMachine = State(initialValue: homeMachine)
        } else if case let .authenticated(user) = authMachine.state {
            _homeMachine = State(initialValue: HomeMachine(user: user))
        } else {
            _homeMachine = State(initialValue: nil)
        }
        let initialNavigationState: AppNavigationMachine.State
        if case .authenticated = authMachine.state {
            initialNavigationState = .active(
                selectedTab: .home,
                path: []
            )
        } else {
            initialNavigationState = .inactive
        }
        _navigationMachine = State(
            initialValue: AppNavigationMachine(state: initialNavigationState)
        )
    }

    private func remoteAgentSignalingConfiguration(
        userID: String
    ) -> RemoteAgentSignalingMachine.Configuration {
        let baseURL: URL
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_API_BASE_URL"
        ],
            let environmentURL = URL(string: value)
        {
            baseURL = environmentURL
        } else {
            baseURL = URL(string: "https://api.agentp.lease")!
        }
        #else
        baseURL = URL(string: "https://api.agentp.lease")!
        #endif
        let sessionCookies = HTTPCookieStorage.shared.cookies?
            .filter { $0.name == "agent_please_session" } ?? []
        let authToken =
            sessionCookies.first { $0.domain == baseURL.host }?.value
            ?? sessionCookies.first?.value
        return RemoteAgentSignalingMachine.Configuration(
            baseURL: baseURL,
            userID: userID,
            role: .controller,
            deviceID: UUID().uuidString,
            deviceName: String(
                ProcessInfo.processInfo.hostName.prefix(64)
            ),
            authToken: authToken
        )
    }

    private var showsGlobalMute: Bool {
        guard let machine = liveConversationCoordinator.activeMachine else {
            return false
        }
        switch machine.state {
        case .idle, .failed, .ended:
            return false;
        default:
            break
        }
        return !navigationMachine.path.contains { destination in
            switch destination {
            case .liveConversation, .liveConversationContinuation:
                true
            default:
                false
            }
        }
    }

    @ViewBuilder
    private var globalMuteButton: some View {
        if let machine = liveConversationCoordinator.activeMachine,
           showsGlobalMute {
            Button {
                machine.send(.microphoneMuteToggled)
            } label: {
                Label(
                    machine.isMicrophoneMuted ? "Unmute" : "Mute",
                    systemImage: machine.isMicrophoneMuted
                        ? "mic.slash.fill"
                        : "mic.fill"
                )
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(machine.isMicrophoneMuted ? .red : .accentColor)
            .padding(.trailing, 20)
            .padding(.bottom, 90)
            .accessibilityLabel(
                machine.isMicrophoneMuted
                    ? "Unmute microphone"
                    : "Mute microphone"
            )
            .accessibilityHint("Controls the active conversation")
        }
    }

    private func openConversation(
        userID: String,
        conversation: SavedConversation
    ) {
        if conversation.id
            == liveConversationCoordinator.ongoingConversationID {
            openLiveConversation(userID: userID)
        } else {
            navigationMachine.send(
                .conversationDetailRequested(
                    userID: userID,
                    conversation: conversation
                )
            )
        }
    }

    private func openLiveConversation(
        userID: String,
        continuation: SavedConversation? = nil
    ) {
        let presentation: LiveConversationCoordinator.Presentation?
        switch continuation {
        case let .some(conversation):
            presentation = liveConversationCoordinator.send(
                .continuationRequested(
                    userID: userID,
                    conversationID: conversation.id,
                    context: conversation.contextText
                )
            )
        case .none:
            presentation = liveConversationCoordinator.send(
                .openRequested(userID: userID)
            )
        }
        switch presentation {
        case let .some(value):
            present(value)
        case .none:
            break
        }
    }

    private func present(
        _ presentation: LiveConversationCoordinator.Presentation
    ) {
        switch presentation.destination {
        case let .conversation(userID):
            navigationMachine.send(
                .liveConversationRequested(userID: userID)
            )
        case let .continuation(userID, context):
            navigationMachine.send(
                .liveConversationContinuationRequested(
                    userID: userID,
                    context: context
                )
            )
        }
    }

    private func tabNavigationStack<Content: View>(
        user: PasskeyUser,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack(path: Binding(
            get: { navigationMachine.path },
            set: { navigationMachine.send(.pathChanged($0)) }
        )) {
            content()
                .navigationDestination(
                    for: AppNavigationMachine.Destination.self
                ) { destination in
                    destinationView(destination, user: user)
                }
        }
    }

    @ViewBuilder
    private func destinationView(
        _ destination: AppNavigationMachine.Destination,
        user: PasskeyUser
    ) -> some View {
        switch destination {
        case let .liveConversation(userID):
            let machine = liveConversationCoordinator.activeMachine
                ?? LiveConversationMachine(userID: userID)
            LiveConversationDestination(
                machine: machine,
                coordinator: liveConversationCoordinator,
                initialContext: nil,
                startOnAppear: machine.state == .idle,
                onDismiss: {
                    liveConversationCoordinator.send(.dismissed)
                    navigationMachine.send(.backRequested)
                }
            )
        case let .liveConversationContinuation(userID, context):
            let machine = liveConversationCoordinator.activeMachine
                ?? LiveConversationMachine(
                    userID: userID,
                    initialContext: context
                )
            LiveConversationDestination(
                machine: machine,
                coordinator: liveConversationCoordinator,
                initialContext: context,
                startOnAppear: machine.state == .idle,
                onDismiss: {
                    liveConversationCoordinator.send(.dismissed)
                    navigationMachine.send(.backRequested)
                }
            )
        case let .conversationDetail(userID, conversation):
            ConversationDetailScreen(
                machine: ConversationHistoryMachine(
                    userID: userID,
                    state: .ready([conversation])
                ),
                conversation: conversation,
                onContinue: {
                    openLiveConversation(
                        userID: userID,
                        continuation: conversation
                    )
                },
                onDismiss: {
                    navigationMachine.send(.backRequested)
                }
            )
        case let .billing(userID):
            BillingDestination(userID: userID)
        case let .deviceEnrollment(userID):
            DeviceEnrollmentScreen(
                machine: DeviceEnrollmentMachine(userID: userID),
                onDismiss: {
                    navigationMachine.send(.backRequested)
                }
            )
        }
    }

    public var body: some View {
        Group {
            if case let .authenticated(user) = authMachine.state {
                if let homeMachine {
                    TabView(selection: Binding(
                        get: { navigationMachine.selectedTab },
                        set: {
                            navigationMachine.send(.tabSelected($0))
                        }
                    )) {
                        tabNavigationStack(user: user) {
                            HomeScreen(
                                machine: homeMachine,
                                onStartLiveConversation: { userID in
                                    openLiveConversation(userID: userID)
                                },
                                onShowAllConversations: {
                                    navigationMachine.send(
                                        .tabSelected(.conversations)
                                    )
                                },
                                onOpenConversation: { userID, conversation in
                                    openConversation(
                                        userID: userID,
                                        conversation: conversation
                                    )
                                },
                                onSignedOut: {
                                    authMachine.send(.sessionCleared)
                                },
                                onOpenBilling: { userID in
                                    navigationMachine.send(
                                        .billingRequested(userID: userID)
                                    )
                                }
                            )
                        }
                        .tabItem {
                            Label("Home", systemImage: "house")
                        }
                        .tag(AppNavigationMachine.Tab.home)

                        tabNavigationStack(user: user) {
                            ConversationHistoryTab(
                                userID: user.id,
                                isActive:
                                    navigationMachine.selectedTab
                                        == .conversations,
                                ongoingConversationID:
                                    liveConversationCoordinator
                                        .ongoingConversationID,
                                onOpenConversation: { conversation in
                                    openConversation(
                                        userID: user.id,
                                        conversation: conversation
                                    )
                                }
                            )
                        }
                        .tabItem {
                            Label(
                                "Conversations",
                                systemImage:
                                    "bubble.left.and.bubble.right"
                            )
                        }
                        .tag(AppNavigationMachine.Tab.conversations)

                        tabNavigationStack(user: user) {
                            RemoteAgentTab(
                                signalingConfiguration:
                                    remoteAgentSignalingConfiguration(
                                        userID: user.id
                                    )
                            )
                        }
                        .tabItem {
                            Label(
                                "Desktop",
                                systemImage: "desktopcomputer"
                            )
                        }
                        .tag(AppNavigationMachine.Tab.desktop)

                        tabNavigationStack(user: user) {
                            SettingsTab(
                                user: user,
                                onDismiss: {
                                    navigationMachine.send(
                                        .tabSelected(.home)
                                    )
                                },
                                onLinkDevice: {
                                    navigationMachine.send(
                                        .deviceEnrollmentRequested(
                                            userID: user.id
                                        )
                                    )
                                },
                                onSignOut: {
                                    homeMachine.send(.signOutRequested)
                                },
                                onUserUpdated: { updatedUser in
                                    authMachine.send(
                                        .userUpdated(updatedUser)
                                    )
                                },
                                onAccountDeleted: {
                                    authMachine.send(.sessionCleared)
                                }
                            )
                        }
                        .tabItem {
                            Label(
                                "Settings",
                                systemImage: "gearshape"
                            )
                        }
                        .tag(AppNavigationMachine.Tab.settings)
                    }
                } else {
                    ProgressView()
                }
            } else {
                AuthScreen(machine: authMachine)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            globalMuteButton
        }
        .appUpdateNudge(appUpdateMachine)
        .task {
            appUpdateMachine.send(.appeared)
        }
        .onChange(of: authMachine.state) { _, state in
            if case let .authenticated(user) = state {
                if homeMachine == nil {
                    homeMachine = HomeMachine(user: user)
                } else {
                    homeMachine?.send(.userUpdated(user))
                }
                if navigationMachine.state == .inactive {
                    navigationMachine.send(.sessionStarted)
                }
            } else {
                homeMachine = nil
                liveConversationCoordinator.send(.sessionEnded)
                navigationMachine.send(.sessionEnded)
            }
        }
        .onChange(of: homeMachine?.state) { _, state in
            if state == .signedOut {
                authMachine.send(.sessionCleared)
            }
        }
    }
}

private struct LiveConversationDestination: View {
    let machine: LiveConversationMachine
    let coordinator: LiveConversationCoordinator
    let initialContext: String?
    let startOnAppear: Bool
    let onDismiss: @MainActor () -> Void

    var body: some View {
        LiveConversationScreen(
            machine: machine,
            startOnAppear: startOnAppear,
            initialContext: initialContext,
            onDismiss: onDismiss
        )
        .onAppear {
            coordinator.send(
                .machineStateChanged(
                    machine: machine,
                    state: machine.state
                )
            )
        }
        .onChange(of: machine.state) { _, state in
            coordinator.send(
                .machineStateChanged(
                    machine: machine,
                    state: state
                )
            )
        }
    }
}

private struct ConversationHistoryTab: View {
    let userID: String
    let isActive: Bool
    let ongoingConversationID: String?
    let onOpenConversation: @MainActor (SavedConversation) -> Void

    @State private var machine: ConversationHistoryMachine

    init(
        userID: String,
        isActive: Bool,
        ongoingConversationID: String?,
        onOpenConversation: @escaping @MainActor (
            SavedConversation
        ) -> Void
    ) {
        self.userID = userID
        self.isActive = isActive
        self.ongoingConversationID = ongoingConversationID
        self.onOpenConversation = onOpenConversation
        _machine = State(
            initialValue: ConversationHistoryMachine(userID: userID)
        )
    }

    var body: some View {
        ConversationHistoryScreen(
            machine: machine,
            showsDismissButton: false,
            ongoingConversationID: ongoingConversationID,
            onOpenConversation: onOpenConversation
        )
        .task(id: isActive) {
            if isActive {
                machine.send(.appeared)
            }
        }
    }
}

private struct RemoteAgentTab: View {
    let signalingConfiguration: RemoteAgentSignalingMachine.Configuration

    @State private var machine = RemoteAgentClientMachine(actors: .live)

    var body: some View {
        RemoteAgentScreen(
            machine: machine,
            signalingConfiguration: signalingConfiguration
        )
    }
}

private struct BillingDestination: View {
    @State private var machine: BillingMachine

    init(userID: String) {
        _machine = State(
            initialValue: BillingMachine(
                actors: .live(userID: userID)
            )
        )
    }

    var body: some View {
        BillingScreen(machine: machine)
    }
}

private struct SettingsTab: View {
    let user: PasskeyUser
    let onDismiss: @MainActor () -> Void
    let onLinkDevice: @MainActor () -> Void
    let onSignOut: @MainActor () -> Void
    let onUserUpdated: @MainActor (PasskeyUser) -> Void
    let onAccountDeleted: @MainActor () -> Void

    @State private var machine: AccountSettingsMachine
    @State private var billingMachine: BillingMachine

    init(
        user: PasskeyUser,
        onDismiss: @escaping @MainActor () -> Void,
        onLinkDevice: @escaping @MainActor () -> Void,
        onSignOut: @escaping @MainActor () -> Void,
        onUserUpdated: @escaping @MainActor (PasskeyUser) -> Void,
        onAccountDeleted: @escaping @MainActor () -> Void
    ) {
        self.user = user
        self.onDismiss = onDismiss
        self.onLinkDevice = onLinkDevice
        self.onSignOut = onSignOut
        self.onUserUpdated = onUserUpdated
        self.onAccountDeleted = onAccountDeleted
        _machine = State(
            initialValue: AccountSettingsMachine(
                user: user,
                actors: .live(userID: user.id)
            )
        )
        _billingMachine = State(
            initialValue: BillingMachine(
                actors: .live(userID: user.id)
            )
        )
    }

    private var backToolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }

    var body: some View {
        AccountSettingsScreen(
            machine: machine,
            billingMachine: billingMachine,
            showsDismissButton: false,
            onLinkDevice: onLinkDevice,
            onSignOut: onSignOut,
            onUserUpdated: onUserUpdated,
            onAccountDeleted: onAccountDeleted
        )
        .id(user.id)
        .toolbar {
            ToolbarItem(placement: backToolbarPlacement) {
                Button(action: onDismiss) {
                    Label("Back", systemImage: "chevron.left")
                }
            }
        }
    }
}

#Preview("Signed out") {
    AgentPleaseRootView(
        authMachine: AuthMachine(state: .idle),
        appUpdateMachine: AppUpdateMachine(
            currentVersion: 0,
            state: .upToDate,
            actors: AppUpdateMachine.Actors(
                checkForUpdate: { 0 },
                openAppStore: {}
            )
        )
    )
}

#Preview("Signed in") {
    AgentPleaseRootView(
        authMachine: AuthMachine(
            state: .authenticated(
                PasskeyUser(
                    id: "preview-user",
                    name: "user-preview-user",
                    displayName: "Agent Please user"
                )
            )
        ),
        homeMachine: HomeMachine(
            state: .signedIn(
                PasskeyUser(
                    id: "preview-user",
                    name: "user-preview-user",
                    displayName: "Agent Please user"
                )
            ),
            actors: HomeMachine.Actors(endSession: {})
        ),
        appUpdateMachine: AppUpdateMachine(
            currentVersion: 0,
            state: .upToDate,
            actors: AppUpdateMachine.Actors(
                checkForUpdate: { 0 },
                openAppStore: {}
            )
        )
    )
}