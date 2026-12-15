import ActivityKit
import AgentPleaseLiveActivity
import AppIntents
import SwiftUI
import WidgetKit

struct AgentPleaseLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: AgentPleaseActivityAttributes.self
        ) { context in
            LiveActivityLockScreenView(state: context.state)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(
                        context.state.isMuted ? "Muted" : "Live",
                        systemImage: context.state.isMuted
                            ? "mic.slash.fill"
                            : "mic.fill"
                    )
                    .font(.caption)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.isScreenSharing {
                        Image(systemName: "rectangle.on.rectangle")
                            .accessibilityLabel("Screen sharing")
                    } else if context.state.isCameraSharing {
                        Image(systemName: "camera.fill")
                            .accessibilityLabel("Camera sharing")
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.status)
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        Button(intent: ToggleAgentPMuteIntent()) {
                            Label(
                                context.state.isMuted ? "Unmute" : "Mute",
                                systemImage: context.state.isMuted
                                    ? "mic.slash.fill"
                                    : "mic.fill"
                            )
                        }
                        .tint(context.state.isMuted ? .orange : .green)

                        Button(intent: EndAgentPConversationIntent()) {
                            Label("End", systemImage: "stop.fill")
                        }
                        .tint(.red)
                    }
                }
            } compactLeading: {
                Image(
                    systemName: context.state.isMuted
                        ? "mic.slash.fill"
                        : "mic.fill"
                )
                .accessibilityLabel(
                    context.state.isMuted ? "Muted" : "Listening"
                )
            } compactTrailing: {
                Text(context.state.isMuted ? "Muted" : "Live")
                    .font(.caption2)
            } minimal: {
                Image(
                    systemName: context.state.isMuted
                        ? "mic.slash.fill"
                        : "mic.fill"
                )
                .accessibilityLabel(
                    context.state.isMuted ? "Muted" : "Listening"
                )
            }
            .keylineTint(
                Color(red: 0.06, green: 0.30, blue: 0.29)
            )
        }
    }
}

private struct LiveActivityLockScreenView: View {
    let state: AgentPleaseActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            Image(
                systemName: state.isMuted
                    ? "mic.slash.fill"
                    : "mic.fill"
            )
            .font(.title2)
            .foregroundStyle(
                state.isMuted
                    ? Color.orange
                    : Color(red: 0.06, green: 0.30, blue: 0.29)
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Agent Please")
                    .font(.headline)
                Text(state.status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button(intent: ToggleAgentPMuteIntent()) {
                Image(
                    systemName: state.isMuted
                        ? "mic.slash.fill"
                        : "mic.fill"
                )
            }
            .accessibilityLabel(state.isMuted ? "Unmute" : "Mute")

            Button(intent: EndAgentPConversationIntent()) {
                Image(systemName: "stop.fill")
            }
            .accessibilityLabel("End conversation")
        }
        .padding(16)
    }
}

#Preview("Lock screen") {
    LiveActivityLockScreenView(
        state: AgentPleaseActivityAttributes.ContentState(
            status: "Listening",
            isMuted: false,
            isScreenSharing: true
        )
    )
}