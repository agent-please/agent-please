import SwiftUI

@MainActor
@Observable
public final class AccountSettingsController {
    public private(set) var state: AccountSettingsMachine.State

    private let machine: AccountSettingsMachine
    private var task: Task<Void, Never>?

    public init(machine: AccountSettingsMachine, user: DesktopAuthUser) {
        self.machine = machine
        state = .editing(
            user: user,
            draftName: user.name,
            save: .idle,
            delete: .idle
        )
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
    }

    public func send(_ event: AccountSettingsMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct AccountSettingsScreen: View {
    @Environment(\.openURL) private var openURL
    private let controller: AccountSettingsController
    private let conversationState: ConversationHistoryMachine.State
    private let storageController: StorageController
    private let handoffController: HandoffController
    private let webBaseURL: URL
    private let onUserUpdated: (DesktopAuthUser) -> Void
    private let onConversationsChanged: () -> Void
    private let onAccountDeleted: () -> Void

    public init(
        controller: AccountSettingsController,
        conversationState: ConversationHistoryMachine.State,
        storageController: StorageController,
        handoffController: HandoffController,
        webBaseURL: URL = DesktopAuthConfiguration.live().webBaseURL,
        onUserUpdated: @escaping (DesktopAuthUser) -> Void = { _ in },
        onConversationsChanged: @escaping () -> Void = {},
        onAccountDeleted: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.conversationState = conversationState
        self.storageController = storageController
        self.handoffController = handoffController
        self.webBaseURL = webBaseURL
        self.onUserUpdated = onUserUpdated
        self.onConversationsChanged = onConversationsChanged
        self.onAccountDeleted = onAccountDeleted
    }

    public var body: some View {
        Group {
            switch controller.state {
            case .deleted:
                ProgressView("Deleting account…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .editing(user, draftName, save, delete):
                Form {
                    Section("Account") {
                        LabeledContent("Account ID", value: user.id)
                        TextField(
                            "Account name",
                            text: Binding(
                                get: { draftName },
                                set: { controller.send(.nameChanged($0)) }
                            )
                        )
                        .disabled(save == .saving || delete == .deleting)
                        Text(
                            "This name is shared with your passkey provider and shown on your account."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        HStack {
                            Button("Save account details") {
                                controller.send(.saveRequested)
                            }
                            .disabled(
                                save == .saving
                                    || draftName.trimmingCharacters(
                                        in: .whitespacesAndNewlines
                                    ).isEmpty
                                    || draftName == user.name
                            )
                            if save == .saving {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        if case let .failed(message) = save {
                            Text(message)
                                .foregroundStyle(.red)
                        }
                    }

                    StorageSettingsSection(
                        controller: storageController,
                        onLocationChanged: onConversationsChanged
                    )

                    HandoffSettingsSection(
                        controller: handoffController,
                        onImported: onConversationsChanged
                    )

                    if case let .ready(conversations, _, _) = conversationState {
                        Section {
                            Text(
                                "\(conversations.count) conversation\(conversations.count == 1 ? "" : "s") on this device"
                            )
                        }
                    }

                    Section("Devices and session") {
                        LabeledContent("Signed in as", value: user.displayName)
                        LabeledContent("Account", value: user.name)
                    }

                    Section("Support and legal") {
                        Button("Support") {
                            openURL(webBaseURL.appending(path: "support"))
                        }
                        Button("Privacy") {
                            openURL(webBaseURL.appending(path: "privacy"))
                        }
                        Button("Terms") {
                            openURL(webBaseURL.appending(path: "terms"))
                        }
                        Button("Account deletion") {
                            openURL(webBaseURL.appending(path: "account-deletion"))
                        }
                    }

                    Section("Danger zone") {
                        Text("Delete account")
                            .font(.headline)
                        Text(
                            "Permanently deletes your account, passkeys, sessions, and server-side records."
                        )
                        switch delete {
                        case .idle, .failed:
                            Button("Delete account", role: .destructive) {
                                controller.send(.deleteRequested)
                            }
                            if case let .failed(message) = delete {
                                Text(message)
                                    .foregroundStyle(.red)
                            }
                        case .confirming:
                            Text("This cannot be undone. Are you sure?")
                            HStack {
                                Button("Cancel", role: .cancel) {
                                    controller.send(.deleteCancelled)
                                }
                                Button("Delete my account", role: .destructive) {
                                    controller.send(.deleteConfirmed)
                                }
                            }
                        case .deleting:
                            ProgressView("Deleting account…")
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .navigationTitle("Settings")
        .onChange(of: controller.state) { _, newState in
            switch newState {
            case let .editing(user, _, _, _):
                onUserUpdated(user)
            case .deleted:
                onAccountDeleted()
            }
        }
    }
}

#Preview("Settings") {
    let user = DesktopAuthUser(
        id: "preview-user",
        name: "ada@example.com",
        displayName: "Ada Lovelace"
    )
    let machine = AccountSettingsMachine(
        user: user,
        actors: AccountSettingsMachine.Actors(
            save: { name in
                DesktopAuthUser(id: user.id, name: name, displayName: name)
            },
            delete: {}
        )
    )
    return AccountSettingsScreen(
        controller: AccountSettingsController(machine: machine, user: user),
        conversationState: .ready(
            conversations: [],
            selected: nil,
            errorMessage: nil
        ),
        storageController: StorageController(
            machine: StorageMachine(
                state: .managed(message: nil),
                actors: StorageMachine.Actors(
                    loadLocation: { .managed },
                    pickFolder: { nil },
                    migrateToFolder: { _ in 0 },
                    switchToManaged: { _ in 0 }
                )
            ),
            state: .managed(message: nil)
        ),
        handoffController: HandoffController(
            machine: HandoffMachine(
                actors: HandoffMachine.Actors(
                    export: { "" },
                    saveFile: { _ in nil },
                    pickAndImport: { nil }
                )
            )
        )
    )
}
