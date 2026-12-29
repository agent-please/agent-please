import SwiftUI

@MainActor
@Observable
public final class LiveConversationController {
    public private(set) var state: LiveConversationMachine.State

    private let machine: LiveConversationMachine
    private var task: Task<Void, Never>?

    public init(
        machine: LiveConversationMachine,
        state: LiveConversationMachine.State = .idle
    ) {
        self.machine = machine
        self.state = state
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
    }

    public func send(_ event: LiveConversationMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct LiveConversationScreen: View {
    private let controller: LiveConversationController
    private let user: DesktopAuthUser
    private let appMachine: MacAppMachine

    public init(
        controller: LiveConversationController,
        user: DesktopAuthUser,
        appMachine: MacAppMachine
    ) {
        self.controller = controller
        self.user = user
        self.appMachine = appMachine
    }

    public var body: some View {
        Group {
            switch controller.state {
            case .idle:
                VStack(spacing: 16) {
                    Text("Live conversation")
                        .font(.largeTitle)
                        .bold()
                    Text(
                        "Speak with Agent P in a full-duplex conversation, with live visual context."
                    )
                    .foregroundStyle(.secondary)
                    Button("Start live conversation") {
                        controller.send(
                            .startRequested(userID: user.id, context: nil)
                        )
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .requestingPermission:
                ProgressView("Requesting microphone access…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .creatingSession:
                ProgressView("Creating your live session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .connecting:
                ProgressView("Connecting to Agent P…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .listening(context), let .thinking(context),
                let .speaking(context):
                liveSurface(context)
            case let .ended(context, reason):
                VStack(alignment: .leading, spacing: 16) {
                    Text("Conversation ended")
                        .font(.largeTitle)
                        .bold()
                    if let reason {
                        Text(reason)
                            .foregroundStyle(.secondary)
                    }
                    transcript(context)
                    HStack {
                        Button("Again") {
                            controller.send(
                                .startRequested(
                                    userID: context.userID,
                                    context: context.continuationContext
                                )
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Close") {
                            appMachine.send(.destinationSelected(.home))
                        }
                    }
                }
                .padding()
            case let .failed(context, message, retryable):
                VStack(alignment: .leading, spacing: 16) {
                    Text(message)
                        .foregroundStyle(.red)
                    if let context {
                        transcript(context)
                    }
                    HStack {
                        if retryable {
                            Button("Try Again") {
                                controller.send(
                                    .startRequested(
                                        userID: user.id,
                                        context: context?.continuationContext
                                    )
                                )
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button("Close") {
                            appMachine.send(.destinationSelected(.home))
                        }
                    }
                }
                .padding()
            }
        }
        .navigationTitle("Live conversation")
    }

    private func liveSurface(
        _ context: LiveConversationMachine.LiveContext
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(
                    {
                        switch controller.state {
                        case .listening: "Listening"
                        case .thinking: "Thinking…"
                        case .speaking: "Speaking"
                        default: "Live"
                        }
                    }()
                )
                .font(.largeTitle)
                .bold()
                if context.muted {
                    Text("Muted")
                        .foregroundStyle(.orange)
                }
            }
            transcript(context)
            Divider()
            HStack(spacing: 12) {
                Button(context.muted ? "Unmute" : "Mute") {
                    controller.send(.muteToggled)
                }
                let cameraActive = context.visual == .active(.camera)
                Button(cameraActive ? "Stop camera" : "Camera") {
                    controller.send(
                        cameraActive
                            ? .visualStopRequested
                            : .visualStartRequested(.camera)
                    )
                }
                let screenActive = context.visual == .active(.screen)
                Button(screenActive ? "Stop sharing" : "Share screen") {
                    controller.send(
                        screenActive
                            ? .visualStopRequested
                            : .visualStartRequested(.screen)
                    )
                }
                Spacer()
                Button("End", role: .destructive) {
                    controller.send(.endRequested)
                }
            }
            switch context.visual {
            case let .starting(kind):
                Text("Starting \(kind.label)…")
                    .foregroundStyle(.secondary)
            case let .failed(_, message):
                Text(message)
                    .foregroundStyle(.red)
            case .off, .active:
                EmptyView()
            }
        }
        .padding()
        .confirmationDialog(
            "Allow this computer action?",
            isPresented: Binding(
                get: { context.computerUseConfirmation != nil },
                set: { isPresented in
                    if !isPresented,
                        let confirmation = context.computerUseConfirmation
                    {
                        controller.send(
                            .computerUseConfirmationResolved(
                                runID: context.runID,
                                confirmationID: confirmation.id,
                                approved: false
                            )
                        )
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Allow") {
                if let confirmation = context.computerUseConfirmation {
                    controller.send(
                        .computerUseConfirmationResolved(
                            runID: context.runID,
                            confirmationID: confirmation.id,
                            approved: true
                        )
                    )
                }
            }
            Button("Deny", role: .cancel) {
                if let confirmation = context.computerUseConfirmation {
                    controller.send(
                        .computerUseConfirmationResolved(
                            runID: context.runID,
                            confirmationID: confirmation.id,
                            approved: false
                        )
                    )
                }
            }
        } message: {
            if let confirmation = context.computerUseConfirmation {
                Text(
                    "Agent P needs approval for a \(confirmation.risk.rawValue) action while working on: \(confirmation.goal)"
                )
            }
        }
    }

    private func transcript(
        _ context: LiveConversationMachine.LiveContext
    ) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if context.transcript.isEmpty {
                    Text("Your transcript will appear here as you talk.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(context.transcript.enumerated()), id: \.offset) {
                    _, message in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            message.role == "user"
                                ? "You"
                                : message.role == "assistant"
                                    ? "Agent P"
                                    : message.role == "tool" ? "Tool" : "System"
                        )
                        .font(.headline)
                        Text(message.text)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .frame(maxHeight: 420)
    }
}

#Preview("Live") {
    LiveConversationScreen(
        controller: LiveConversationController(
            machine: LiveConversationMachine(
                actors: LiveConversationMachine.Actors(
                    requestPermission: {},
                    createSession: { _ in
                        throw DesktopFeatureError("Preview")
                    },
                    connect: { _, _, _ in
                        throw DesktopFeatureError("Preview")
                    },
                    startAudio: { _, _ in
                        throw DesktopFeatureError("Preview")
                    },
                    saveConversation: { _ in },
                    startVisual: { _, _, _ in
                        throw DesktopFeatureError("Preview")
                    },
                    search: { _ in
                        throw DesktopFeatureError("Preview")
                    }
                )
            )
        ),
        user: DesktopAuthUser(
            id: "preview-user",
            name: "ada@example.com",
            displayName: "Ada Lovelace"
        ),
        appMachine: MacAppMachine()
    )
}
