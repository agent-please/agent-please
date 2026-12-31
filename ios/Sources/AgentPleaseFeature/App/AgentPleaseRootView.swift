import SwiftUI
import UniformTypeIdentifiers

public struct AgentPleaseRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var authMachine: AuthMachine
    @State private var homeMachine: HomeMachine?
    @State private var navigationMachine: AppNavigationMachine
    @State private var appUpdateMachine: AppUpdateMachine
    @State private var liveConversationCoordinator: LiveConversationCoordinator
    @State private var storageController: ConversationStorageController

    public init(
        authMachine: AuthMachine = AuthMachine(),
        homeMachine: HomeMachine? = nil,
        appUpdateMachine: AppUpdateMachine? = nil,
        conversationStorage: ConversationStorageController? = nil,
        liveConversationActors: LiveConversationMachine.Actors? = nil
    ) {
        let storage = conversationStorage ?? ConversationStorageController(actors: .init(
            environment: PlatformConversationStorageEnvironment(),
            createManagedStore: { ManagedConversationStore.shared },
            createDirectoryStore: { DirectoryConversationStore(rootURL: $0) },
            requestPermission: { url in
                guard url.startAccessingSecurityScopedResource() else { return false }
                url.stopAccessingSecurityScopedResource()
                return true
            }
        ))
        _storageController = State(initialValue: storage)
        _liveConversationCoordinator = State(initialValue: LiveConversationCoordinator { userID, context in
            LiveConversationMachine(
                userID: userID, savedConversation: context, actors: liveConversationActors, conversationStorage: storage
            )
        })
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
                    conversation: conversation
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
                ?? LiveConversationMachine(
                    userID: userID,
                    conversationStorage: storageController
                )
            LiveConversationDestination(
                machine: machine,
                coordinator: liveConversationCoordinator,
                initialContext: nil,
                startOnAppear: true,
                onDismiss: {
                    liveConversationCoordinator.send(.dismissed)
                    navigationMachine.send(.backRequested)
                }
            )
        case let .liveConversationContinuation(userID, context):
            let machine = liveConversationCoordinator.activeMachine
                ?? LiveConversationMachine(
                    userID: userID,
                    initialContext: context,
                    conversationStorage: storageController
                )
            LiveConversationDestination(
                machine: machine,
                coordinator: liveConversationCoordinator,
                initialContext: context,
                startOnAppear: true,
                onDismiss: {
                    liveConversationCoordinator.send(.dismissed)
                    navigationMachine.send(.backRequested)
                }
            )
        case let .conversationDetail(userID, conversation):
            if let store = storageController.activeStore {
                ConversationDetailScreen(
                    machine: ConversationHistoryMachine(
                        userID: userID,
                        state: .ready([conversation]),
                        actors: .live(userID: userID, store: store)
                    ),
                    conversation: conversation,
                    onContinue: {
                        openLiveConversation(userID: userID, continuation: conversation)
                    },
                    onDismiss: {
                        navigationMachine.send(.backRequested)
                    }
                )
            } else {
                Text(storageController.errorMessage ?? "Loading conversations…")
            }
        case let .billing(userID):
            BillingDestination(userID: userID)
        case let .deviceEnrollment(userID):
            DeviceEnrollmentScreen(
                machine: DeviceEnrollmentMachine(userID: userID),
                onDismiss: {
                    navigationMachine.send(.backRequested)
                }
            )
        case let .remoteDevice(userID, device):
            RemoteDeviceScreen(device: device, userID: userID)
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
                                conversationStorage: storageController,
                                isActive: navigationMachine.selectedTab == .home,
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
                            if let store = storageController.activeStore {
                                ConversationHistoryTab(
                                    userID: user.id,
                                    isActive: navigationMachine.selectedTab == .conversations,
                                    ongoingConversationID: liveConversationCoordinator.ongoingConversationID,
                                    onOpenConversation: { conversation in
                                        openConversation(userID: user.id, conversation: conversation)
                                    },
                                    store: store
                                )
                                .id(ObjectIdentifier(store))
                            } else {
                                Text(storageController.errorMessage ?? "Loading conversations…")
                                    .navigationTitle("History")
                            }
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
                            DevicesScreen(
                                userID: user.id,
                                onConnect: { device in
                                    navigationMachine.send(
                                        .remoteDeviceRequested(
                                            userID: user.id,
                                            device: device
                                        )
                                    )
                                }
                            )
                        }
                        .tabItem {
                            Label(
                                "Devices",
                                systemImage: "desktopcomputer"
                            )
                        }
                        .tag(AppNavigationMachine.Tab.devices)

                        tabNavigationStack(user: user) {
                            SettingsTab(
                                user: user,
                                storageController: storageController,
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
        .sheet(
            isPresented: Binding(
                get: { storageController.artifactPrompt != nil || storageController.state == .choosingArtifactWorkingDirectory },
                set: { _ in }
            )
        ) {
            ArtifactWorkingFolderScreen(storage: storageController)
                .presentationDetents([.medium])
                .interactiveDismissDisabled()
        }
        .task {
            appUpdateMachine.send(.appeared)
            await storageController.sendAndSettle(.appeared)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                appUpdateMachine.send(.foregrounded)
            }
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

private struct ArtifactWorkingFolderScreen: View {
    let storage: ConversationStorageController
    @State private var showsFolderPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save conversation artifact?").font(.headline)
            if let prompt = storage.artifactPrompt {
                Text(prompt.message)
                Button(prompt.action) { storage.send(.artifactFolderPickerRequested) }
                    .buttonStyle(.borderedProminent)
                Button("Not now", role: .cancel) { storage.send(.artifactPermissionDeclined) }
                    .buttonStyle(.bordered)
            }
        }
        .padding()
        .onChange(of: storage.state) { _, state in
            showsFolderPicker = state == .choosingArtifactWorkingDirectory
        }
        .fileImporter(
            isPresented: $showsFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: { result in
                switch result {
                case let .success(urls):
                    if let url = urls.first {
                        storage.send(.artifactFolderSelected(url))
                    } else {
                        storage.send(.artifactFolderPickerFailed("No folder was selected."))
                    }
                case let .failure(error):
                    storage.send(.artifactFolderPickerFailed(error.localizedDescription))
                }
            },
            onCancellation: { storage.send(.artifactFolderPickerCancelled) }
        )
    }
}

#Preview("Save artifact permission") {
    let storage = ConversationStorageController(actors: .init(
        loadLocation: { .managed }, saveLocation: { _ in }, loadWorkingDirectory: { nil },
        saveWorkingDirectory: { _ in }, clearWorkingDirectory: {},
        createManagedStore: { ManagedConversationStore.shared },
        createDirectoryStore: { DirectoryConversationStore(rootURL: $0) },
        requestPermission: { _ in false }
    ))
    ArtifactWorkingFolderScreen(storage: storage).task {
        await storage.sendAndSettle(.artifactRequested(.init(
            sessionIdentifier: "preview",
            call: .init(name: "save_artifact", callId: "preview", arguments: ["filename": "notes.md", "content": ""]),
            conversation: .init(id: "preview", userID: "preview", provider: .vertexGemini,
                                createdAt: Date(), updatedAt: Date(), messages: []),
            respond: { _ in }
        )))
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
        ) -> Void,
        store: ConversationStore
    ) {
        self.userID = userID
        self.isActive = isActive
        self.ongoingConversationID = ongoingConversationID
        self.onOpenConversation = onOpenConversation
        _machine = State(
            initialValue: ConversationHistoryMachine(
                userID: userID,
                actors: .live(
                    userID: userID,
                    store: store
                )
            )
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
    let storageController: ConversationStorageController
    let onDismiss: @MainActor () -> Void
    let onLinkDevice: @MainActor () -> Void
    let onSignOut: @MainActor () -> Void
    let onUserUpdated: @MainActor (PasskeyUser) -> Void
    let onAccountDeleted: @MainActor () -> Void

    @State private var machine: AccountSettingsMachine
    @State private var billingMachine: BillingMachine
    @State private var showsWorkingDirectoryPicker = false

    init(
        user: PasskeyUser,
        storageController: ConversationStorageController,
        onDismiss: @escaping @MainActor () -> Void,
        onLinkDevice: @escaping @MainActor () -> Void,
        onSignOut: @escaping @MainActor () -> Void,
        onUserUpdated: @escaping @MainActor (PasskeyUser) -> Void,
        onAccountDeleted: @escaping @MainActor () -> Void
    ) {
        self.user = user
        self.storageController = storageController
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
            storageController: storageController,
            billingMachine: billingMachine,
            showsDismissButton: false,
            onLinkDevice: onLinkDevice,
            onSignOut: onSignOut,
            onUserUpdated: onUserUpdated,
            onAccountDeleted: onAccountDeleted
        )
        .id(user.id)
        .task {
            storageController.send(.appeared)
        }
        .onChange(of: storageController.state) { _, state in
            if case .choosingWorkingDirectory = state {
                showsWorkingDirectoryPicker = true
            }
        }
        .fileImporter(
            isPresented: $showsWorkingDirectoryPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: { result in
                switch result {
                case let .success(urls):
                    if let url = urls.first {
                        storageController.send(.workingDirectorySelected(url))
                    } else {
                        storageController.send(.workingDirectoryPickerFailed("No folder was selected."))
                    }
                case let .failure(error):
                    storageController.send(.workingDirectoryPickerFailed(error.localizedDescription))
                }
            },
            onCancellation: {
                storageController.send(.workingDirectoryPickerCancelled)
            }
        )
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