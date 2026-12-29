import SwiftUI

@MainActor
@Observable
public final class StorageController {
    public private(set) var state: StorageMachine.State

    private let machine: StorageMachine
    private var task: Task<Void, Never>?

    public init(machine: StorageMachine, state: StorageMachine.State = .loading) {
        self.machine = machine
        self.state = state
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
        Task {
            await machine.send(.appeared)
        }
    }

    public func send(_ event: StorageMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct StorageSettingsSection: View {
    private let controller: StorageController
    private let onLocationChanged: () -> Void

    public init(
        controller: StorageController,
        onLocationChanged: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.onLocationChanged = onLocationChanged
    }

    public var body: some View {
        Section("Conversations and files") {
            switch controller.state {
            case .loading:
                ProgressView("Reading storage settings…")
            case let .managed(message):
                Text("Conversations are stored in Agent Please's managed local storage.")
                Text(
                    "Location: \(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("agent-please").path)"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Button("Choose working folder") {
                    controller.send(.chooseFolderRequested)
                }
                if let message {
                    Text(message)
                        .foregroundStyle(.secondary)
                }
            case .choosingFolder:
                ProgressView("Choose a working folder…")
            case .migrating:
                ProgressView("Moving conversations…")
            case let .workingDirectory(path, message):
                Text("Conversations are stored in your working folder.")
                Text("Location: \(path.path)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Change working folder") {
                        controller.send(.chooseFolderRequested)
                    }
                    Button("Move to managed storage") {
                        controller.send(.useManagedRequested)
                    }
                }
                if let message {
                    Text(message)
                        .foregroundStyle(.secondary)
                }
            case .confirmingManaged:
                Text("Move back to Agent Please's managed storage?")
                HStack {
                    Button("Move and switch") {
                        controller.send(.managedConfirmed(importExisting: true))
                    }
                    Button("Switch without importing") {
                        controller.send(.managedConfirmed(importExisting: false))
                    }
                    Button("Cancel", role: .cancel) {
                        controller.send(.managedCancelled)
                    }
                }
            case let .failed(_, message):
                Text(message)
                    .foregroundStyle(.red)
                Button("Try Again") {
                    controller.send(.appeared)
                }
            }
        }
        .onChange(of: controller.state) { oldState, newState in
            guard case .migrating = oldState else { return }
            switch newState {
            case .managed, .workingDirectory:
                onLocationChanged()
            default:
                break
            }
        }
    }
}