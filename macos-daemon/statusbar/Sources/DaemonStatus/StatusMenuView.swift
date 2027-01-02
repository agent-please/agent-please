import AppKit
import SwiftUI

struct StatusMenuView: View {
    let model: DaemonStatusModel

    private var snapshot: DaemonStatusSnapshot? {
        switch model.state {
        case .loading:
            nil
        case let .ready(status), let .confirmingUpdate(status), let .updating(status):
            status
        case let .failed(_, previous):
            previous
        }
    }

    private var isConfirmingUpdate: Bool {
        if case .confirmingUpdate = model.state {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if let snapshot {
                deviceDetails(snapshot)
                if let error = snapshot.lastError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                updateSection(snapshot)
                if statusVersion(snapshot) > appVersion {
                    Button("Relaunch to finish update") {
                        model.send(.relaunchRequested)
                    }
                }
            } else if case let .failed(message, _) = model.state {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking daemon status…")
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
            controls
        }
        .padding(16)
        .frame(width: 320)
        .alert(
            "Update Agent Please Daemon?",
            isPresented: Binding(
                get: { isConfirmingUpdate },
                set: { if !$0 { model.send(.updateCancelled) } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                model.send(.updateCancelled)
            }
            Button("Update Now") {
                model.send(.updateConfirmed)
            }
        } message: {
            if let snapshot {
                Text(
                    "This stops \(snapshot.activeTaskCount) active task(s), downloads and verifies the release, then restarts the daemon."
                )
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    model.isDebug
                        ? "Agent Please Daemon (Debug)"
                        : "Agent Please Daemon"
                )
                .font(.headline)
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func deviceDetails(_ status: DaemonStatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Device", value: status.deviceName)
            if status.hostname != status.deviceName {
                LabeledContent("Hostname", value: status.hostname)
            }
            LabeledContent("Version", value: status.version)
            LabeledContent(
                "Active tasks",
                value: String(status.activeTaskCount)
            )
            if let lastConnectedAtMs = status.lastConnectedAtMs {
                LabeledContent("Last connected") {
                    Text(
                        Date(timeIntervalSince1970: Double(lastConnectedAtMs) / 1000),
                        style: .relative
                    )
                }
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private func updateSection(_ status: DaemonStatusSnapshot) -> some View {
        if model.isDebug {
            Text("Debug build — updates are disabled.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if status.updateState == "installing" {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing update…")
            }
        } else if status.updateState == "installed" {
            Text("Update installed. The daemon is restarting…")
                .foregroundStyle(.green)
        } else if status.updateState == "failed" {
            Text(status.updateError ?? "The update failed.")
                .foregroundStyle(.red)
            if let update = status.availableUpdate {
                Button("Retry Update to \(update.version)") {
                    model.send(.updateRequested)
                }
                .buttonStyle(.borderedProminent)
            }
        } else if let update = status.availableUpdate {
            VStack(alignment: .leading, spacing: 6) {
                Text("Version \(update.version) is available")
                    .font(.callout)
                    .fontWeight(.semibold)
                Button("Update Now") {
                    model.send(.updateRequested)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Open Devices") {
                    model.send(.openDevicesRequested)
                }
                Spacer()
                Button("Reconnect") {
                    model.send(.reconnectRequested)
                }
            }
            HStack {
                Button("View Logs") {
                    model.send(.openLogsRequested)
                }
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
    }

    private var statusText: String {
        switch model.state {
        case .loading:
            "Checking status…"
        case let .ready(status):
            if status.isOnline {
                "Online"
            } else if status.relayState == "connecting" {
                "Connecting…"
            } else {
                "Reconnecting…"
            }
        case .confirmingUpdate:
            "Update available"
        case .updating:
            "Updating…"
        case .failed:
            "Status unavailable"
        }
    }

    private var statusColor: Color {
        switch model.state {
        case .loading, .updating:
            .orange
        case let .ready(status):
            status.isOnline ? .green : .orange
        case .confirmingUpdate:
            .blue
        case .failed:
            .red
        }
    }

    private var appVersion: Int {
        let value = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0"
        return statusVersionNumber(value)
    }

    private func statusVersion(_ status: DaemonStatusSnapshot) -> Int {
        statusVersionNumber(status.version)
    }

    private func statusVersionNumber(_ value: String) -> Int {
        Int(value.replacingOccurrences(of: "daemon-v", with: "")) ?? 0
    }
}

struct StatusBarIcon: View {
    let state: DaemonStatusState

    static let agentPFaceImage: NSImage = {
        guard let url = Bundle.module.url(
            forResource: "AgentPFace",
            withExtension: "png"
        ),
        let image = NSImage(contentsOf: url) else {
            return NSImage(size: NSSize(width: 128, height: 128))
        }
        image.isTemplate = false
        return image
    }()

    var body: some View {
        Image(nsImage: statusImage)
            .accessibilityLabel(accessibilityLabel)
    }

    private var statusImage: NSImage {
        let image = NSImage(size: NSSize(width: 29, height: 18))
        image.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        Self.agentPFaceImage.draw(
            in: NSRect(x: 0, y: 0, width: 18, height: 18),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        color.setFill()
        NSBezierPath(
            ovalIn: NSRect(x: 21, y: 5, width: 7, height: 7)
        ).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    private var color: NSColor {
        switch state {
        case .loading, .updating:
            .systemOrange
        case let .ready(status):
            status.isOnline ? .systemGreen : .systemOrange
        case .confirmingUpdate:
            .systemBlue
        case .failed:
            .systemRed
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .loading:
            "Agent Please daemon status: checking"
        case let .ready(status):
            status.isOnline
                ? "Agent Please daemon status: online"
                : "Agent Please daemon status: reconnecting"
        case .confirmingUpdate:
            "Agent Please daemon status: update available"
        case .updating:
            "Agent Please daemon status: updating"
        case .failed:
            "Agent Please daemon status: unavailable"
        }
    }
}