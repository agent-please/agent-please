import SwiftUI

private struct SettingsListStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.listStyle(.insetGrouped)
        #else
        content.listStyle(.inset)
        #endif
    }
}

private enum SettingsSection: String, CaseIterable {
    case account
    case conversations
    case devices
    case support
    case danger

    var title: String {
        switch self {
        case .account:
            "Account"
        case .conversations:
            "Conversations and files"
        case .devices:
            "Devices and session"
        case .support:
            "Support and legal"
        case .danger:
            "Danger zone"
        }
    }
}

public struct AccountSettingsScreen: View {
    private let machine: AccountSettingsMachine
    private let billingMachine: BillingMachine?
    private let showsDismissButton: Bool
    private let onDismiss: @MainActor () -> Void
    private let onLinkDevice: @MainActor () -> Void
    private let onSignOut: @MainActor () -> Void
    private let onUserUpdated: @MainActor (PasskeyUser) -> Void
    private let onAccountDeleted: @MainActor () -> Void
    private let storageController: ConversationStorageController
    private let handoffController: ConversationHandoffController

    @State private var accountName: String
    @State private var showsHandoffImporter = false

    public init(
        machine: AccountSettingsMachine,
        storageController: ConversationStorageController,
        handoffController: ConversationHandoffController? = nil,
        billingMachine: BillingMachine? = nil,
        showsDismissButton: Bool = true,
        onDismiss: @escaping @MainActor () -> Void = {},
        onLinkDevice: @escaping @MainActor () -> Void = {},
        onSignOut: @escaping @MainActor () -> Void = {},
        onUserUpdated: @escaping @MainActor (PasskeyUser) -> Void = { _ in },
        onAccountDeleted: @escaping @MainActor () -> Void = {}
    ) {
        self.machine = machine
        self.storageController = storageController
        self.handoffController =
            handoffController
            ?? ConversationHandoffController(
                storageController: storageController
            )
        self.billingMachine = billingMachine
        self.showsDismissButton = showsDismissButton
        self.onDismiss = onDismiss
        self.onLinkDevice = onLinkDevice
        self.onSignOut = onSignOut
        self.onUserUpdated = onUserUpdated
        self.onAccountDeleted = onAccountDeleted
        switch machine.state {
        case let .editing(user, _),
             let .saving(user),
             let .notifyingProvider(user),
             let .saved(user),
             let .confirmingDeletion(user),
             let .deleting(user),
             let .deleted(user, _):
            _accountName = State(initialValue: user.name)
        }
    }

    public var body: some View {
        List {
            ForEach(SettingsSection.allCases.filter { $0 != .danger || !isDeleted }, id: \.self) { section in
                NavigationLink {
                    sectionForm(section)
                } label: {
                    Text(section.title)
                }
            }
        }
        .modifier(SettingsListStyle())
        .navigationTitle("Settings")
        .toolbar {
            if showsDismissButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
        .onChange(of: machine.state) { _, state in
            if case let .saved(user) = state {
                accountName = user.name
                onUserUpdated(user)
            }
            if case .deleted = state {
                onAccountDeleted()
            }
        }
    }

    private func sectionForm(_ selectedSection: SettingsSection) -> some View {
        Form {
            if selectedSection == .account {
                Section {
                    Image("AgentPAccountSettings", bundle: .module)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 120, maxHeight: 120)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }

                Section {
                    TextField("Account name", text: $accountName)
                        .textContentType(.name)
                        .autocorrectionDisabled()

                    if case let .editing(_, message?) = machine.state {
                        Text(message)
                            .foregroundStyle(BrandTheme.errorText)
                    }

                    if case .saved = machine.state {
                        Text(
                            "Account details saved. Your passkey provider may apply the updated sign-in name where supported."
                        )
                        .foregroundStyle(BrandTheme.secondaryText)
                    }

                    Button {
                        machine.send(
                            .saveRequested(
                                accountName: accountName
                            ))
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save account details")
                        }
                    }
                    .disabled(isSaving)

                    if let billingMachine {
                        NavigationLink {
                            BillingScreen(machine: billingMachine)
                        } label: {
                            Label(
                                "Credits and billing",
                                systemImage: "creditcard"
                            )
                        }
                    }
                } header: {
                    Text("Account")
                } footer: {
                    Text(
                        "This name is used as both the WebAuthn user.name and displayName. It does not need to be unique. Saving also asks supported providers to update the sign-in name for existing passkeys; a provider may keep its own passkey title."
                    )
                }

            }

            if selectedSection == .conversations {
                Section {
                    switch storageController.state {
                    case .restoring:
                        ProgressView("Checking storage…")
                    case .managed:
                        Text(
                            "Conversations are stored in app-managed storage. No folder permission is needed."
                        )
                        Button("Choose working folder") {
                            storageController.send(
                                .workingDirectorySelectionRequested
                            )
                        }
                    case .choosingWorkingDirectory, .choosingArtifactWorkingDirectory:
                        ProgressView("Choose a working folder…")
                    case .migratingToWorkingDirectory:
                        ProgressView("Moving conversations…")
                    case let .workingDirectory(name):
                        Text("Working folder: \(name)")
                        Button("Move back to managed storage") {
                            storageController.send(.useManagedRequested)
                        }
                    case .migratingToManaged, .resettingManaged:
                        ProgressView("Moving conversations…")
                    case let .permissionRequired(name):
                        Text(
                            "Reconnect \(name) to continue using its conversations."
                        )
                        Button("Reconnect working folder") {
                            storageController.send(
                                .workingDirectoryPermissionRequested
                            )
                        }
                        Button("Use managed storage instead") {
                            storageController.send(.useManagedRequested)
                        }
                    case .reconnectingWorkingDirectory:
                        ProgressView("Requesting folder access…")
                    case .confirmingManagedReset:
                        Text(
                            "Switching to managed storage will not import the conversations in the working folder. The folder itself is not deleted."
                        )
                        Button("Switch without importing") {
                            storageController.send(.managedResetConfirmed)
                        }
                        Button("Cancel", role: .cancel) {
                            storageController.send(.managedResetCancelled)
                        }
                    }
                    if let message = storageController.errorMessage {
                        Text(message)
                            .foregroundStyle(BrandTheme.errorText)
                    }

                    Text("Move conversations to another device")
                        .font(.headline)
                        .padding(.top, 8)
                    Text(
                        "Export a versioned handoff file, then import it on the other device. This does not continuously sync devices."
                    )
                    Button("Export conversations") {
                        handoffController.send(.exportRequested)
                    }
                    Button("Import handoff file") {
                        showsHandoffImporter = true
                    }
                    if let exported = handoffController.exported {
                        handoffShareLink(exported)
                    }
                    if case .imported = handoffController.state {
                        Text(
                            "Imported \(handoffController.importedConversationCount) conversations."
                        )
                    }
                    if let message = handoffController.errorMessage {
                        Text(message)
                            .foregroundStyle(BrandTheme.errorText)
                    }
                } header: {
                    Text("Conversations and files")
                }

            }

            if selectedSection == .devices {
                Section {
                    Button("Link a device") {
                        onLinkDevice()
                    }
                    Button("Sign out") {
                        onSignOut()
                    }
                } header: {
                    Text("Devices and session")
                }

            }

            if selectedSection == .support {
                Section {
                    Link(
                        "Privacy policy",
                        destination: URL(string: "https://agentp.lease/privacy")!
                    )
                    Link(
                        "Terms of service",
                        destination: URL(string: "https://agentp.lease/terms")!
                    )
                    Link(
                        "Account deletion instructions",
                        destination: URL(
                            string: "https://agentp.lease/account-deletion"
                        )!
                    )
                    Link(
                        "Support",
                        destination: URL(string: "https://agentp.lease/support")!
                    )
                } header: {
                    Text("Support and legal")
                }

                #if DEBUG
                    Section {
                        NavigationLink {
                            BillingTestScreen()
                        } label: {
                            Label("Billing test lab", systemImage: "testtube.2")
                        }
                    } header: {
                        Text("Developer")
                    }
                #endif

            }

            if selectedSection == .danger {
                Section {
                    if case let .deleted(_, localCleanupFailed) = machine.state {
                        Text(
                            localCleanupFailed
                                ? "Account deleted. Local conversation history could not be removed."
                                : "Account deleted."
                        )
                        .foregroundStyle(BrandTheme.secondaryText)
                    } else {
                        Button("Delete account", role: .destructive) {
                            machine.send(.deleteRequested)
                        }
                        .disabled(isSaving)
                    }
                } header: {
                    Text("Danger zone")
                } footer: {
                    Text(
                        "Permanently deletes your passkey account, sessions, device links, and server-side data. This cannot be undone."
                    )
                }
            }
        }
        .navigationTitle(selectedSection.title)
        .confirmationDialog(
            "Delete account?",
            isPresented: Binding(
                get: {
                    if case .confirmingDeletion = machine.state {
                        true
                    } else {
                        false
                    }
                },
                set: { isPresented in
                    if !isPresented {
                        machine.send(.deleteCancelled)
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete account", role: .destructive) {
                machine.send(.deleteConfirmed)
            }
            Button("Cancel", role: .cancel) {
                machine.send(.deleteCancelled)
            }
        } message: {
            Text(
                "This permanently deletes your account and associated server data."
            )
        }
    }

    private func handoffShareLink(
        _ package: ConversationHandoffMachine.Package
    ) -> some View {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = (try? encoder.encode(package)) ?? Data()
        return ShareLink(
            item: data,
            preview: SharePreview(
                "Agent Please conversation handoff"
            )
        ) {
            Label(
                "Share handoff file",
                systemImage: "square.and.arrow.up"
            )
        }
    }

    private var isSaving: Bool {
        switch machine.state {
        case .saving, .notifyingProvider, .deleting:
            true
        case .editing, .saved, .confirmingDeletion, .deleted:
            false
        }
    }

    private var isDeleted: Bool {
        if case .deleted = machine.state {
            true
        } else {
            false
        }
    }
}

private let previewUser = PasskeyUser(
    id: "preview-user",
    name: "user-preview-user",
    displayName: "Agent Please user"
)

@MainActor private let previewStorageController = ConversationStorageController(
    actors: ConversationStorageMachine.Actors(
        environment: PlatformConversationStorageEnvironment(),
        createManagedStore: { ManagedConversationStore() },
        createDirectoryStore: { DirectoryConversationStore(rootURL: $0) },
        requestPermission: { _ in false }
    )
)

private let previewActors = AccountSettingsMachine.Actors(
    updateAccountProfile: { accountName in
        PasskeyUser(
            id: previewUser.id,
            name: accountName,
            displayName: accountName
        )
    },
    signalAccountMetadata: { _ in }
)

#Preview("Editing") {
    NavigationStack {
        AccountSettingsScreen(
            machine: AccountSettingsMachine(
                user: previewUser,
                actors: previewActors
            ),
            storageController: previewStorageController
        )
    }
}

#Preview("Saved") {
    NavigationStack {
        AccountSettingsScreen(
            machine: AccountSettingsMachine(
                state: .saved(previewUser),
                actors: previewActors
            ),
            storageController: previewStorageController
        )
    }
}

#Preview("Failed") {
    NavigationStack {
        AccountSettingsScreen(
            machine: AccountSettingsMachine(
                state: .editing(
                    previewUser,
                    errorMessage: "The account could not be updated."
                ),
                actors: previewActors
            ),
            storageController: previewStorageController
        )
    }
}