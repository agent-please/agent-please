import SwiftUI

@MainActor
@Observable
public final class HandoffController {
    public private(set) var state: HandoffMachine.State

    private let machine: HandoffMachine
    private var task: Task<Void, Never>?

    public init(machine: HandoffMachine, state: HandoffMachine.State = .idle) {
        self.machine = machine
        self.state = state
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
    }

    public func send(_ event: HandoffMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct HandoffSettingsSection: View {
    private let controller: HandoffController
    private let onImported: () -> Void

    public init(
        controller: HandoffController,
        onImported: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.onImported = onImported
    }

    public var body: some View {
        Section("Conversation handoff") {
            switch controller.state {
            case .idle:
                HStack {
                    Button("Export conversations") {
                        controller.send(.exportRequested)
                    }
                    Button("Import conversations") {
                        controller.send(.importRequested)
                    }
                }
            case .exporting:
                ProgressView("Preparing the handoff file…")
            case .exported:
                Text("Your handoff file is ready.")
                HStack {
                    Button("Save to file") {
                        controller.send(.saveRequested)
                    }
                    Button("Dismiss") {
                        controller.send(.dismissed)
                    }
                }
            case .saving:
                ProgressView("Saving the handoff file…")
            case let .saved(path):
                Text("Saved to \(path)")
                Button("Done") {
                    controller.send(.dismissed)
                }
            case .importing:
                ProgressView("Importing conversations…")
            case let .imported(count):
                Text(
                    "Imported \(count) conversation\(count == 1 ? "" : "s")."
                )
                Button("Done") {
                    controller.send(.dismissed)
                }
            case let .failed(message):
                Text(message)
                    .foregroundStyle(.red)
                Button("Try Again") {
                    controller.send(.dismissed)
                }
            }
        }
        .onChange(of: controller.state) { _, newState in
            if case .imported = newState {
                onImported()
            }
        }
    }
}