import AgentPleaseFeature
import Foundation
import SwiftUI

struct ContentView: View {
    #if DEBUG
    @State private var artifactFrames = ArtifactTestFrames()
    #endif

    var body: some View {
        #if DEBUG
        if ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_BILLING_TEST"
        ] == "1" {
            NavigationStack {
                BillingTestScreen()
            }
        } else if ProcessInfo.processInfo.environment["AGENT_PLEASE_STORAGE_TEST"] == "1"
                    || ProcessInfo.processInfo.arguments.contains("--artifact-ui-test") {
            let user = PasskeyUser(
                id: ProcessInfo.processInfo.environment["AGENT_PLEASE_ARTIFACT_TEST_USER"] ?? "storage-test",
                name: "Storage Test", displayName: "Storage Test"
            )
            let artifactTest = ProcessInfo.processInfo.arguments.contains("--artifact-ui-test")
            let storage = ConversationStorageController(actors: .init(
                loadLocation: { .managed }, saveLocation: { _ in }, loadWorkingDirectory: { nil },
                saveWorkingDirectory: { _ in }, clearWorkingDirectory: {},
                createManagedStore: { ManagedConversationStore.shared },
                createDirectoryStore: { DirectoryConversationStore(rootURL: $0) },
                requestPermission: { _ in false }
            ))
            AgentPleaseRootView(
                authMachine: AuthMachine(state: .authenticated(user)),
                homeMachine: HomeMachine(
                    state: .signedIn(user),
                    actors: HomeMachine.Actors(endSession: {})
                ),
                appUpdateMachine: AppUpdateMachine(
                    currentVersion: 0,
                    state: .upToDate,
                    actors: .init(checkForUpdate: { 0 }, openAppStore: {})
                ),
                conversationStorage: artifactTest ? storage : nil,
                liveConversationActors: artifactTest ? .init(
                    createSession: { _, _, _ in
                        .init(id: UUID().uuidString, provider: .vertexGemini,
                              transport: .relayWebSocket(URL(string: "wss://example.invalid")!))
                    },
                    connect: { [artifactFrames] _, _ in
                        await artifactFrames.connection()
                    },
                    nextFrame: { try await $0.nextFrame() }
                ) : nil
            )
            .safeAreaInset(edge: .top) {
                if artifactTest {
                    Button("Request test artifact") {
                        Task {
                            await artifactFrames.yield(.data(Data(
                                #"{"type":"tool_call","name":"save_artifact","callId":"\#(UUID())","arguments":{"filename":"notes.md","content":"Test artifact"}}"#.utf8
                            )))
                        }
                    }

                }
            }
        } else {
            AgentPleaseRootView()
        }
        #else
        AgentPleaseRootView()
        #endif
    }
}

#Preview {
    ContentView()
}

#if DEBUG
private actor ArtifactTestFrames {
    private var continuation: AsyncStream<LiveConversationMachine.TransportFrame>.Continuation?

    func connection() -> LiveConversationMachine.ConnectionResource {
        let frames = AsyncStream<LiveConversationMachine.TransportFrame>.makeStream()
        continuation = frames.continuation
        let iterator = Iterator(frames.stream.makeAsyncIterator())
        return .init(nextFrame: { await iterator.next() }, sendAudio: { _ in }, sendText: { _ in },
                     interrupt: {}, end: { frames.continuation.finish() }, close: { frames.continuation.finish() })
    }

    func yield(_ frame: LiveConversationMachine.TransportFrame) {
        continuation?.yield(frame)
    }

    private actor Iterator {
        private var iterator: AsyncStream<LiveConversationMachine.TransportFrame>.Iterator

        init(_ iterator: AsyncStream<LiveConversationMachine.TransportFrame>.Iterator) {
            self.iterator = iterator
        }

        func next() async -> LiveConversationMachine.TransportFrame? {
            var current = iterator
            let frame = await current.next(isolation: self)
            iterator = current
            return frame
        }
    }
}
#endif
