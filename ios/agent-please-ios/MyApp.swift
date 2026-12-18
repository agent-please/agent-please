import AgentPleaseFeature
import AgentPleaseLiveActivity
import Combine
import Foundation
import SwiftUI

#if DEBUG
@MainActor
final class LiveActivityTestHarness: ObservableObject {
    @Published private(set) var status = "Starting"
    private let coordinator = LiveActivityCoordinator()

    func start() {
        Task { [weak self] in
            guard let self else {
                return
            }
            let coordinator = self.coordinator
            await coordinator.observe { state in
                guard state.endRequested else {
                    return
                }
                self.status = "End Requested"
                Task { await coordinator.end() }
            }
            await coordinator.updateStatus(
                "Listening",
                isMuted: false
            )
            self.status = "Active"
        }
    }
}
#endif

@main struct MyApp: App {
    #if DEBUG
    @StateObject private var liveActivityTestHarness =
        LiveActivityTestHarness()
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .overlay(alignment: .top) {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment[
                        "AGENT_PLEASE_LIVE_ACTIVITY_TEST"
                    ] == "1" {
                        Text(liveActivityTestHarness.status)
                            .accessibilityIdentifier(
                                "live-activity-test-status"
                            )
                            .font(.caption)
                            .padding(6)
                            .background(.black.opacity(0.7))
                            .foregroundStyle(.white)
                    }
                    #endif
                }
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment[
                        "AGENT_PLEASE_LIVE_ACTIVITY_TEST"
                    ] == "1" {
                        liveActivityTestHarness.start()
                    }
                    if ProcessInfo.processInfo.environment[
                        "AGENT_PLEASE_AUDIO_REGRESSION_TEST"
                    ] == "1" {
                        let audio = LiveConversationMachine.AudioEngineResource()
                        do {
                            try await audio.requestPermission()
                            let stream = try await audio.start()
                            var bufferCount = 0
                            for await data in stream {
                                bufferCount += data.isEmpty ? 0 : 1
                                if bufferCount >= 200 {
                                    break
                                }
                            }
                            await audio.stop()
                            exit(0)
                        } catch {
                            // ! XCUITest fails when the app stays alive after a capture error.
                        }
                    }
                    #endif
                }
        }
    }
}
