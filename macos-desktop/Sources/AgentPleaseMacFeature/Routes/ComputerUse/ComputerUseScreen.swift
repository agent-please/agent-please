import SwiftUI

@MainActor
@Observable
public final class ComputerUseController {
    public private(set) var state: ComputerUseMachine.State

    private let machine: ComputerUseMachine
    private var task: Task<Void, Never>?

    public init(
        machine: ComputerUseMachine,
        state: ComputerUseMachine.State = .idle
    ) {
        self.machine = machine
        self.state = state
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
    }

    public func start(goal: String) {
        Task {
            await machine.send(
                .start(
                    ComputerUseMachine.Request(
                        goal: goal,
                        sourceBundleID: Bundle.main.bundleIdentifier,
                        allowedBundleIDs: Set(
                            [Bundle.main.bundleIdentifier].compactMap { $0 }
                        )
                    )
                )
            )
        }
    }

    public func resolveConfirmation(_ approved: Bool) {
        Task {
            await machine.send(
                .confirmationResolved(
                    runID: currentRunID,
                    approved
                )
            )
        }
    }

    public func stop() {
        Task {
            await machine.send(.stopRequested)
        }
    }

    private var currentRunID: String {
        switch state {
        case let .running(run),
            let .acting(run),
            let .requestingAppPermission(run, _),
            let .confirming(run, _):
            run.request.id
        default:
            ""
        }
    }
}

public struct ComputerUseScreen: View {
    @State private var goal = ""
    private let controller: ComputerUseController

    public init(controller: ComputerUseController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Computer Use")
                .font(.largeTitle)
                .bold()
            Text(
                "Ask Agent P to operate an app through its accessibility controls."
            )
            .foregroundStyle(.secondary)

            HStack {
                TextField("For example, open Safari", text: $goal)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(start)
                Button("Run", action: start)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        goal.trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty
                    )
            }

            stateContent

            Spacer()
        }
        .padding()
        .navigationTitle("Computer Use")
    }

    @ViewBuilder
    private var stateContent: some View {
        switch controller.state {
        case .idle:
            Text("Try a simple command such as “scroll down” or “open Safari”.")
                .foregroundStyle(.secondary)
        case let .running(run):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView("Working…")
                if let app = run.observation?.app {
                    Text("Observing \(app.name)")
                        .foregroundStyle(.secondary)
                }
                Button("Stop") {
                    controller.stop()
                }
            }
        case .acting:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView("Performing the action…")
                Button("Stop") {
                    controller.stop()
                }
            }
        case .verifying:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView("Verifying the result…")
                Button("Stop") {
                    controller.stop()
                }
            }
        case let .requestingAppPermission(_, app):
            ProgressView("Waiting for permission to control \(app.name)…")
        case let .confirming(_, pending):
            VStack(alignment: .leading, spacing: 8) {
                Text("Confirm \(pending.risk.rawValue) action")
                    .font(.headline)
                Text(
                    "Agent Please needs your approval before performing this action."
                )
                HStack {
                    Button("Allow") {
                        controller.resolveConfirmation(true)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Deny", role: .cancel) {
                        controller.resolveConfirmation(false)
                    }
                }
            }
        case let .needsInput(question):
            Text(question)
        case let .escalated(reason):
            Text(reason)
                .foregroundStyle(.secondary)
        case let .completed(message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case .stopped:
            Text("Stopped")
                .foregroundStyle(.secondary)
        }
    }

    private func start() {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        controller.start(goal: trimmed)
    }
}

#Preview("Computer Use") {
    let app = ComputerUseMachine.AppIdentity(
        bundleID: "com.example.editor",
        name: "Editor",
        processIdentifier: 42
    )
    let observation = ComputerUseMachine.Observation(
        app: app,
        windowTitle: "Document",
        focusedElementID: nil,
        elements: [],
        screenshotJPEG: nil
    )
    let machine = ComputerUseMachine(
        actors: ComputerUseMachine.Actors(
            observe: { _, _ in observation },
            decide: { _, _, _, _ in .done("Done") },
            perform: { _ in },
            requestAppPermission: { _ in true }
        )
    )
    return ComputerUseScreen(
        controller: ComputerUseController(machine: machine)
    )
}