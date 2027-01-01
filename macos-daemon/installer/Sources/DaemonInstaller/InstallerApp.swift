import AppKit
import SwiftUI

@main
struct AgentPleaseDaemonInstallerApp: App {
    var body: some Scene {
        WindowGroup("Agent Please Daemon") {
            InstallerScreen()
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

struct InstallerScreen: View {
    @State private var machine = InstallerMachine()
    @State private var installerIO = InstallerIO()
    @State private var state: InstallerMachine.State
    private let previewState: InstallerMachine.State?

    init(previewState: InstallerMachine.State? = nil) {
        self.previewState = previewState
        _state = State(initialValue: previewState ?? .ready)
    }

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Agent Please Daemon")
                    .font(.title2)
                    .fontWeight(.semibold)
                Text(stateDescription)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let failureMessage = failureMessage {
                Text(failureMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case .installing = state {
                ProgressView()
                    .controlSize(.small)
            }

            actionButtons
        }
        .padding(32)
        .frame(width: 460)
    }

    private var stateDescription: String {
        switch state {
        case .ready:
            "Installs a background agent that runs tasks on this Mac with your user permissions. It starts when you sign in and appears in Devices on your other signed-in devices."
        case .installing:
            "Installing the daemon and opening Agent Please sign-in. Complete the passkey prompt in your browser; this window will update when installation finishes."
        case .completed:
            "The daemon is installed and running. Open Devices on the web or your phone to start a task."
        case .failed:
            "The daemon could not be installed. Review the error below and try again."
        }
    }

    private var failureMessage: String? {
        if case let .failed(message) = state {
            return message
        }
        return nil
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch state {
        case .ready:
            HStack {
                Button("Cancel") {
                    Task { await advance(.cancelRequested) }
                }
                .keyboardShortcut(.cancelAction)
                Button("Install") {
                    Task { await advance(.installRequested) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .disabled(previewState != nil)
        case .installing:
            Button("Installing…") {}
                .disabled(true)
        case .completed:
            HStack {
                Button("Open Devices") {
                    Task { await advance(.openDevicesRequested) }
                }
                Button("Done") {
                    Task { await advance(.cancelRequested) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        case .failed:
            HStack {
                Button("Cancel") {
                    Task { await advance(.cancelRequested) }
                }
                .keyboardShortcut(.cancelAction)
                Button("Try Again") {
                    Task { await advance(.installRequested) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @MainActor
    private func advance(_ event: InstallerMachine.Event) async {
        let transition = await machine.send(event)
        state = transition.state
        for effect in transition.effects {
            switch effect {
            case .installDaemon:
                do {
                    _ = try await installerIO.installDaemon()
                    await advance(.installSucceeded)
                } catch {
                    await advance(.installFailed(error.localizedDescription))
                }
            case .openDevices:
                if let url = URL(string: "https://agentp.lease/devices") {
                    NSWorkspace.shared.open(url)
                }
            case .quit:
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

struct InstallerScreen_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            InstallerScreen(previewState: .ready)
                .previewDisplayName("Ready")
            InstallerScreen(previewState: .installing)
                .previewDisplayName("Installing")
            InstallerScreen(previewState: .completed)
                .previewDisplayName("Completed")
            InstallerScreen(previewState: .failed("The sign-in callback timed out."))
                .previewDisplayName("Failed")
        }
    }
}
