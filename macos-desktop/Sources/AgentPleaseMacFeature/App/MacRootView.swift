import AuthenticationServices
import SwiftUI

public struct MacRootView: View {
    @Environment(\.webAuthenticationSession)
    private var webAuthenticationSession

    @State private var machine: MacAppMachine
    #if DEBUG
    @State private var agentMachine: DesktopAgentMachine
    #endif
    @State private var conversationController: ConversationHistoryController?
    @State private var billingController: BillingController?
    @State private var settingsController: AccountSettingsController?
    @State private var storageController: StorageController?
    @State private var handoffController: HandoffController?
    @State private var liveController: LiveConversationController?
    @State private var enrollmentController: DeviceEnrollmentController?
    #if DEBUG
    @State private var computerUseController: ComputerUseController?
    #endif
    @State private var featureError: String?
    private let authMachine: DesktopAuthMachine?

    public init(
        machine: MacAppMachine = MacAppMachine(),
        authMachine: DesktopAuthMachine? = nil
    ) {
        _machine = State(initialValue: machine)
        #if DEBUG
        _agentMachine = State(
            initialValue: DesktopAgentMachine(actors: .live())
        )
        #endif
        self.authMachine = authMachine
    }

    public var body: some View {
        DesktopAuthGate(
            machine: authMachine,
            configuration: .live(),
            browserAuthenticate: { url in
                try await authenticateInBrowser(using: url)
            }
        ) { authMachine, user in
            navigationContent(authMachine: authMachine, user: user)
        }
    }

    @MainActor
    private func authenticateInBrowser(using url: URL) async throws -> URL {
        do {
            return try await webAuthenticationSession.authenticate(
                using: url,
                callback: .customScheme("agentplease"),
                additionalHeaderFields: [:]
            )
        } catch let error as ASWebAuthenticationSessionError
            where error.code == .canceledLogin
        {
            throw DesktopAuthError.cancelled
        }
    }

    @ViewBuilder
    private func navigationContent(
        authMachine: DesktopAuthMachine,
        user: DesktopAuthUser
    ) -> some View {
        NavigationSplitView {
            List(
                selection: Binding<MacAppMachine.Destination?>(
                    get: {
                        if case let .browsing(destination) = machine.state {
                            destination
                        } else {
                            nil
                        }
                    },
                    set: { destination in
                        if let destination {
                            machine.send(.destinationSelected(destination))
                        }
                    }
                )
            ) {
                ForEach(MacAppMachine.Destination.allCases, id: \.self) { destination in
                    Label(destination.title, systemImage: destination.symbolName)
                        .tag(destination)
                }
            }
            .navigationTitle("Agent Please")
            .safeAreaInset(edge: .bottom) {
                signedInFooter(
                    authMachine: authMachine,
                    user: user,
                    onAccountSettings: {
                        machine.send(.destinationSelected(.settings))
                    }
                )
            }
        } detail: {
            destinationContent(authMachine: authMachine, user: user)
        }
        .task(id: user.id) {
            await loadFeatureControllers(for: user)
        }
        .onDisappear {
            resetFeatureControllers()
        }
    }

    @ViewBuilder
    private func destinationContent(
        authMachine: DesktopAuthMachine,
        user: DesktopAuthUser
    ) -> some View {
        switch machine.state {
        case .browsing(.home):
            if let conversationController, let billingController {
                HomeScreen(
                    user: user,
                    conversationController: conversationController,
                    billingController: billingController,
                    appMachine: machine
                )
            } else {
                featureLoadingView(user: user)
            }
        case .browsing(.live):
            if let liveController {
                LiveConversationScreen(
                    controller: liveController,
                    user: user,
                    appMachine: machine
                )
            } else {
                featureLoadingView(user: user)
            }
        case .browsing(.history):
            if let conversationController {
                ConversationHistoryScreen(
                    controller: conversationController,
                    appMachine: machine
                )
            } else {
                featureLoadingView(user: user)
            }
        case .browsing(.billing):
            if let billingController {
                BillingScreen(
                    controller: billingController,
                    webBaseURL: DesktopAuthConfiguration.live().webBaseURL
                )
            } else {
                featureLoadingView(user: user)
            }
        case .browsing(.linkDevice):
            if let enrollmentController {
                DeviceEnrollmentScreen(
                    controller: enrollmentController,
                    onDismiss: {
                        machine.send(.destinationSelected(.settings))
                    }
                )
            } else {
                featureLoadingView(user: user)
            }
        case .browsing(.settings):
            if let settingsController,
                let conversationController,
                let storageController,
                let handoffController
            {
                AccountSettingsScreen(
                    controller: settingsController,
                    conversationState: conversationController.state,
                    storageController: storageController,
                    handoffController: handoffController,
                    webBaseURL: DesktopAuthConfiguration.live().webBaseURL,
                    onUserUpdated: { updatedUser in
                        authMachine.send(.userUpdated(updatedUser))
                    },
                    onConversationsChanged: {
                        conversationController.send(.refreshRequested)
                    },
                    onAccountDeleted: {
                        authMachine.send(.localSessionEnded)
                        resetFeatureControllers()
                    }
                )
            } else {
                featureLoadingView(user: user)
            }
        #if DEBUG
        case .browsing(.agent):
            DesktopAgentScreen(
                machine: agentMachine,
                userID: user.id
            )
        case .browsing(.computerUse):
            if let computerUseController {
                ComputerUseScreen(controller: computerUseController)
            } else {
                featureLoadingView(user: user)
            }
        #endif
        }
    }

    @ViewBuilder
    private func featureLoadingView(user: DesktopAuthUser) -> some View {
        if let featureError {
            ContentUnavailableView {
                Label("Agent Please couldn't open its local store", systemImage: "externaldrive")
            } description: {
                Text(featureError)
            } actions: {
                Button("Try Again") {
                    self.featureError = nil
                    Task {
                        await loadFeatureControllers(for: user, force: true)
                    }
                }
            }
        } else {
            ProgressView("Opening your local space…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadFeatureControllers(
        for user: DesktopAuthUser,
        force: Bool = false
    ) async {
        guard force || conversationController == nil else { return }
        featureError = nil
        do {
            let store = try await Task.detached(priority: .userInitiated) {
                try await ConversationStorage.live()
            }.value
            let api = DesktopAPIClient()
            conversationController = ConversationHistoryController(
                machine: ConversationHistoryMachine(
                    actors: .live(store: store, userID: user.id)
                )
            )
            billingController = BillingController(
                machine: BillingMachine(
                    actors: .live(api: api, userID: user.id)
                )
            )
            settingsController = AccountSettingsController(
                machine: AccountSettingsMachine(
                    user: user,
                    actors: .live(api: api, userID: user.id)
                ),
                user: user
            )
            storageController = StorageController(
                machine: StorageMachine(
                    actors: .live(storage: store)
                )
            )
            handoffController = HandoffController(
                machine: HandoffMachine(
                    actors: .live(storage: store)
                )
            )
            liveController = LiveConversationController(
                machine: LiveConversationMachine(
                    actors: .live(api: api, store: store, userID: user.id)
                )
            )
            enrollmentController = DeviceEnrollmentController(
                machine: DeviceEnrollmentMachine(
                    actors: .live(
                        api: api,
                        userID: user.id,
                        webBaseURL: DesktopAuthConfiguration.live().webBaseURL
                    )
                )
            )
            #if DEBUG
            computerUseController = ComputerUseController(
                machine: ComputerUseMachine(
                    actors: .live(
                        api: api,
                        userID: user.id
                    )
                )
            )
            #endif
        } catch {
            featureError = error.localizedDescription
        }
    }

    private func resetFeatureControllers() {
        conversationController = nil
        billingController = nil
        settingsController = nil
        storageController = nil
        handoffController = nil
        liveController = nil
        enrollmentController = nil
        #if DEBUG
        computerUseController = nil
        #endif
        featureError = nil
    }

    private func signedInFooter(
        authMachine: DesktopAuthMachine,
        user: DesktopAuthUser,
        onAccountSettings: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(user.displayName)
                .font(.headline)
            Text(user.name)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Account settings", action: onAccountSettings)
                .buttonStyle(.borderless)
            Button("Sign Out") {
                authMachine.send(.signOutRequested)
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

public struct DesktopAuthGate<AuthenticatedContent: View>: View {
    @State private var machine: DesktopAuthMachine
    private let authenticatedContent:
        (DesktopAuthMachine, DesktopAuthUser) -> AuthenticatedContent

    public init(
        machine: DesktopAuthMachine? = nil,
        configuration: DesktopAuthConfiguration = .live(),
        browserAuthenticate: @escaping @MainActor (URL) async throws -> URL = {
            _ in throw DesktopAuthError.browserUnavailable
        },
        @ViewBuilder authenticatedContent: @escaping (
            DesktopAuthMachine,
            DesktopAuthUser
        ) -> AuthenticatedContent
    ) {
        if let machine {
            _machine = State(initialValue: machine)
        } else {
            _machine = State(
                initialValue: DesktopAuthMachine(
                    configuration: configuration,
                    actors: .live(
                        configuration: configuration,
                        browserAuthenticate: browserAuthenticate
                    )
                )
            )
        }
        self.authenticatedContent = authenticatedContent
    }

    public var body: some View {
        Group {
            switch machine.state {
            case .loading:
                ProgressView("Restoring your session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .authenticated(user):
                authenticatedContent(machine, user)
            case .signedOut, .openingBrowser, .exchangingCode, .failed:
                DesktopAuthScreen(machine: machine)
            }
        }
        .task {
            machine.send(.appeared)
        }
    }
}

#Preview("Signed Out") {
    MacRootView(
        authMachine: DesktopAuthMachine(state: .signedOut, actors: .preview)
    )
}

#Preview("Signed In") {
    MacRootView(
        authMachine: DesktopAuthMachine(
            state: .authenticated(
                DesktopAuthUser(
                    id: "preview-user",
                    name: "preview-user",
                    displayName: "Agent Please User"
                )
            ),
            actors: .preview
        )
    )
}
