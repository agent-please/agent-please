import SwiftUI

public struct AgentPleaseRootView: View {
    @State private var authMachine: AuthMachine
    @State private var homeMachine: HomeMachine?
    @State private var navigationMachine: AppNavigationMachine
    @State private var appUpdateMachine: AppUpdateMachine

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
            LiveConversationDestination(
                userID: userID,
                startOnAppear: true,
                onDismiss: {
                    navigationMachine.send(.backRequested)
                }
            )
        case let .liveConversationContinuation(userID, context):
            LiveConversationDestination(
                userID: userID,
                initialContext: context,
                startOnAppear: true,
                onDismiss: {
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
                    navigationMachine.send(
                        .liveConversationContinuationRequested(
                            userID: userID,
                            context: conversation.contextText
                        )
                    )
                },
                onDismiss: {
                    navigationMachine.send(.backRequested)
                }
            )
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
                                    navigationMachine.send(
                                        .liveConversationRequested(
                                            userID: userID
                                        )
                                    )
                                },
                                onShowAllConversations: {
                                    navigationMachine.send(
                                        .tabSelected(.conversations)
                                    )
                                },
                                onOpenConversation: { userID, conversation in
                                    navigationMachine.send(
                                        .conversationDetailRequested(
                                            userID: userID,
                                            conversation: conversation
                                        )
                                    )
                                },
                                onSignedOut: {
                                    authMachine.send(.sessionCleared)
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
                                onOpenConversation: { conversation in
                                    navigationMachine.send(
                                        .conversationDetailRequested(
                                            userID: user.id,
                                            conversation: conversation
                                        )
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
    let userID: String
    let initialContext: String?
    let startOnAppear: Bool
    let onDismiss: @MainActor () -> Void

    @State private var machine: LiveConversationMachine

    init(
        userID: String,
        initialContext: String? = nil,
        startOnAppear: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.userID = userID
        self.initialContext = initialContext
        self.startOnAppear = startOnAppear
        self.onDismiss = onDismiss
        _machine = State(
            initialValue: LiveConversationMachine(
                userID: userID,
                initialContext: initialContext
            )
        )
    }

    var body: some View {
        LiveConversationScreen(
            machine: machine,
            startOnAppear: startOnAppear,
            initialContext: initialContext,
            onDismiss: onDismiss
        )
    }
}

private struct ConversationHistoryTab: View {
    let userID: String
    let isActive: Bool
    let onOpenConversation: @MainActor (SavedConversation) -> Void

    @State private var machine: ConversationHistoryMachine

    init(
        userID: String,
        isActive: Bool,
        onOpenConversation: @escaping @MainActor (
            SavedConversation
        ) -> Void
    ) {
        self.userID = userID
        self.isActive = isActive
        self.onOpenConversation = onOpenConversation
        _machine = State(
            initialValue: ConversationHistoryMachine(userID: userID)
        )
    }

    var body: some View {
        ConversationHistoryScreen(
            machine: machine,
            showsDismissButton: false,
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

private struct SettingsTab: View {
    let user: PasskeyUser
    let onDismiss: @MainActor () -> Void
    let onLinkDevice: @MainActor () -> Void
    let onSignOut: @MainActor () -> Void
    let onUserUpdated: @MainActor (PasskeyUser) -> Void
    let onAccountDeleted: @MainActor () -> Void

    @State private var machine: AccountSettingsMachine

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