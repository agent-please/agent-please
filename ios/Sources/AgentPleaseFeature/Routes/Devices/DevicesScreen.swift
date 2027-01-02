import SwiftUI

public struct DevicesScreen: View {
    @State private var machine: ConnectedDevicesMachine
    private let userID: String
    private let onConnect: (DaemonDevice) -> Void

    public init(
        userID: String,
        onConnect: @escaping (DaemonDevice) -> Void
    ) {
        _machine = State(initialValue: ConnectedDevicesMachine())
        self.userID = userID
        self.onConnect = onConnect
    }

    public var body: some View {
        List {
            switch machine.state.connection {
            case .idle, .connecting:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Looking for your devices…")
                }
            case let .failed(message):
                VStack(alignment: .leading, spacing: 12) {
                    Text(message)
                        .foregroundStyle(.red)
                    Button("Try Again") {
                        machine.send(.startRequested(userID: userID))
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .connected:
                if machine.state.devices.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("No connected devices", systemImage: "desktopcomputer")
                            .font(.headline)
                        Text(
                            "Install Agent Please Daemon on a Mac, Windows, or Linux computer and sign in to the same account."
                        )
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else {
                    Section("Connected devices") {
                        ForEach(machine.state.devices) { device in
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                    .font(.title2)
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(device.name)
                                        .font(.headline)
                                    if let hostname = device.hostname, hostname != device.name {
                                            Text("\(hostname) · Online · Agent Please Daemon")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("Online · Agent Please Daemon")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                }
                                Spacer()
                                Button("Connect") {
                                    onConnect(device)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .navigationTitle("Devices")
        .onAppear {
            machine.send(.startRequested(userID: userID))
        }
        .onDisappear {
            machine.send(.stopRequested)
        }
    }
}

public struct RemoteDeviceScreen: View {
    @State private var machine: RemoteDeviceMachine
    @State private var goal = ""
    @State private var isUpdateConfirmationPresented = false
    private let userID: String

    public init(device: DaemonDevice, userID: String) {
        _machine = State(
            initialValue: RemoteDeviceMachine(device: device, userID: userID)
        )
        self.userID = userID
    }

    public var body: some View {
        List {
            Section("Connection") {
                switch machine.state.phase {
                case .connecting:
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting to \(machine.state.device.name)…")
                    }
                case .connected:
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case let .failed(message):
                    VStack(alignment: .leading, spacing: 12) {
                        Text(message)
                            .foregroundStyle(.red)
                        Button("Try Again") {
                            machine.send(.retryRequested)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .disconnected:
                    Text("Disconnected")
                        .foregroundStyle(.secondary)
                }
                if let hostname = machine.state.device.hostname,
                   hostname != machine.state.device.name {
                    LabeledContent("Hostname", value: hostname)
                }
                if let errorMessage = machine.state.errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            if let update = machine.state.availableUpdate {
                Section("Update available") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Version \(update.version)")
                            .font(.headline)
                        Text(
                            "Installing stops any active task, downloads and verifies the release, then restarts the daemon."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)

                        switch machine.state.updateStatus {
                        case .idle, .failed:
                            if let error = machine.state.updateError {
                                Text(error)
                                    .font(.callout)
                                    .foregroundStyle(.red)
                            }
                            HStack {
                                Button("Update Now") {
                                    isUpdateConfirmationPresented = true
                                }
                                .buttonStyle(.borderedProminent)
                                Button("Later") {
                                    machine.send(.updateDismissed)
                                }
                                .buttonStyle(.bordered)
                            }
                        case .installing:
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Installing…")
                            }
                        case .installed:
                            Label(
                                "Update installed. Reconnecting…",
                                systemImage: "checkmark.circle.fill"
                            )
                            .foregroundStyle(.green)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if machine.state.conversationsLoaded {
                Section("Conversations") {
                    Button("New conversation") {
                        machine.send(.newConversationRequested)
                    }
                    if machine.state.conversationOrder.isEmpty {
                        Text("No conversations on this device yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(machine.state.conversationOrder, id: \.self) { id in
                        if let conversation = machine.state.conversations[id] {
                            Button {
                                machine.send(.conversationSelected(id))
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(conversation.title)
                                        .lineLimit(1)
                                    Text(
                                        "\(conversation.messageCount) messages\(conversation.activeTaskId == nil ? "" : " · Running")"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section {
                    if let conversation = selectedConversation {
                        Text(conversation.title)
                            .font(.headline)
                    } else {
                        Text("Start a conversation")
                            .font(.headline)
                        Text(
                            "Ask this device to do something, then keep following up in the same conversation. The transcript is stored on the device and can be resumed after reconnecting."
                        )
                        .foregroundStyle(.secondary)
                    }
                    ForEach(conversationMessages) { message in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(message.role == .user ? "You" : "Agent P")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(message.text)
                        }
                    }
                    if selectedConversation != nil && conversationMessages.isEmpty {
                        Text("No messages yet.")
                            .foregroundStyle(.secondary)
                    }
                    TextField(
                        "Message this device…",
                        text: Binding(
                            get: { machine.state.composer },
                            set: { machine.send(.composerChanged($0)) }
                        ),
                        axis: .vertical
                    )
                    .lineLimit(2...5)
                    HStack {
                        Button(selectedConversation == nil ? "Start conversation" : "Send") {
                            machine.send(.conversationSendRequested)
                        }
                        .disabled(
                            machine.state.phase != .connected
                                || machine.state.composer
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .isEmpty
                        )
                        if activeConversationTask != nil {
                            Button("Stop task", role: .destructive) {
                                machine.send(.conversationStopRequested)
                            }
                        }
                    }
                }
            } else if let snapshot = selectedSnapshot {
                Section("Current task") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(snapshot.goal)
                            .font(.headline)
                        Text(snapshot.state.rawValue.capitalized)
                            .font(.subheadline)
                            .foregroundStyle(statusColor(snapshot.state))
                        if let provider = snapshot.provider {
                            Text(provider)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(
                            "\(snapshot.toolCount) tools · step \(snapshot.stepCount)"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let message = snapshot.message, !message.isEmpty {
                            Text(message)
                                .font(.callout)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if machine.state.selectedTaskID != nil {
                Section("Current task") {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Starting task…")
                    }
                }
            }

            if !machine.state.conversationsLoaded && machine.state.taskOrder.count > 1 {
                Section("Tasks") {
                    ForEach(machine.state.taskOrder, id: \.self) { taskID in
                        if let snapshot = machine.state.snapshots[taskID] {
                            Button {
                                machine.send(.taskSelected(taskID))
                            } label: {
                                HStack {
                                    Text(snapshot.goal)
                                        .lineLimit(1)
                                    Spacer()
                                    if taskID == machine.state.selectedTaskID {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section("Activity") {
                if machine.state.activities.isEmpty {
                    Text("No activity yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(machine.state.activities) {
                        activity in
                        Text(activity.text)
                            .font(.callout)
                            .foregroundStyle(activity.isError ? .red : .primary)
                    }
                }
            }

            if !machine.state.conversationsLoaded {
                Section("New task") {
                    TextField(
                        "What should this device do?",
                        text: $goal,
                        axis: .vertical
                    )
                    .lineLimit(2...5)
                    Button("Run task") {
                        machine.send(.taskStartRequested(goal))
                        goal = ""
                    }
                    .disabled(
                        machine.state.phase != .connected
                            || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }

            if !machine.state.conversationsLoaded,
               let snapshot = selectedSnapshot,
               !snapshot.state.isTerminal {
                Section {
                    Button("Stop task", role: .destructive) {
                        machine.send(.taskStopRequested)
                    }
                }
            }
        }
        .navigationTitle(machine.state.device.name)
        .onAppear {
            machine.send(.startRequested)
        }
        .onDisappear {
            machine.send(.disconnectRequested)
        }
        .alert(
            "Install daemon update?",
            isPresented: $isUpdateConfirmationPresented
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Update Now") {
                machine.send(.updateInstallRequested)
            }
        } message: {
            Text(
                "This stops any active task on this device and restarts the daemon after installing."
            )
        }
    }

    private var selectedSnapshot: DaemonTaskSnapshot? {
        guard let taskID = machine.state.selectedTaskID else {
            return nil
        }
        return machine.state.snapshots[taskID]
    }

    private var selectedConversation: ConversationSummary? {
        guard let conversationID = machine.state.selectedConversationID else {
            return nil
        }
        return machine.state.conversations[conversationID]
    }

    private var conversationMessages: [ConversationMessage] {
        guard let conversationID = machine.state.selectedConversationID else {
            return []
        }
        return machine.state.conversationMessages[conversationID] ?? []
    }

    private var activeConversationTask: DaemonTaskSnapshot? {
        guard let conversationID = machine.state.selectedConversationID else {
            return nil
        }
        return (machine.state.conversationTasks[conversationID] ?? [])
            .compactMap { machine.state.snapshots[$0] }
            .first { !$0.state.isTerminal }
    }

    private func statusColor(_ state: DaemonTaskState) -> Color {
        switch state {
        case .succeeded:
            .green
        case .failed, .stopped:
            .red
        case .running, .preparing, .queued, .stopping:
            .orange
        }
    }
}

#Preview("Devices") {
    NavigationStack {
        DevicesScreen(userID: "preview-user") { _ in }
    }
}

#Preview("Remote device") {
    NavigationStack {
        RemoteDeviceScreen(
            device: DaemonDevice(
                id: "mac-1",
                role: .desktop,
                name: "Studio Mac"
            ),
            userID: "preview-user"
        )
    }
}