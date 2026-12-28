import AgentPleaseFeature
import Foundation
import SwiftUI

struct ContentView: View {
    #if DEBUG
    @State private var artifactFrames = ArtifactTestFrames()
    @State private var historyFixtureStorage = ConversationStorageController(actors: .init(
        loadLocation: { .workingDirectory(name: "Test Working Folder") },
        saveLocation: { _ in },
        loadWorkingDirectory: { URL(fileURLWithPath: "/Test Working Folder") },
        saveWorkingDirectory: { _ in },
        clearWorkingDirectory: {},
        createManagedStore: { ManagedConversationStore.shared },
        createDirectoryStore: { _ in WorkingFolderHistoryFixture() },
        requestPermission: { _ in true }
    ))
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
                    || ProcessInfo.processInfo.arguments.contains("--artifact-ui-test")
                    || ProcessInfo.processInfo.arguments.contains("--shared-folder-ui-test")
                    || ProcessInfo.processInfo.arguments.contains("--working-folder-history-test") {
            let user = PasskeyUser(
                id: ProcessInfo.processInfo.environment["AGENT_PLEASE_ARTIFACT_TEST_USER"] ?? "storage-test",
                name: "Storage Test", displayName: "Storage Test"
            )
            let artifactTest = ProcessInfo.processInfo.arguments.contains("--artifact-ui-test")
            let sharedFolderTest = ProcessInfo.processInfo.arguments.contains("--shared-folder-ui-test")
            let historyTest = ProcessInfo.processInfo.arguments.contains("--working-folder-history-test")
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
                conversationStorage: historyTest ? historyFixtureStorage : (artifactTest ? storage : nil),
                liveConversationActors: (artifactTest || sharedFolderTest) ? .init(
                    createSession: { _, _, _ in
                        .init(id: UUID().uuidString, provider: .vertexGemini,
                              transport: .relayWebSocket(URL(string: "wss://example.invalid")!))
                    },
                    connect: { [artifactFrames] _, _ in
                        await artifactFrames.connection()
                    },
                    nextFrame: { try await $0.nextFrame() },
                    sendText: { [artifactFrames] _, text in
                        if sharedFolderTest, let shareIdentifier = text.split(separator: " ").last,
                           shareIdentifier.hasPrefix("folder-") {
                            await artifactFrames.receiveShareIdentifier(String(shareIdentifier.dropLast()))
                        }
                    },
                    sendToolResponse: { [artifactFrames] _, response in
                        if sharedFolderTest { await artifactFrames.receiveFileResponse(response) }
                    }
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
                if sharedFolderTest {
                    Button("Read shared fixture again") {
                        Task { await artifactFrames.readSharedFixtureAgain() }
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
private actor WorkingFolderHistoryFixture: ConversationStore {
    func list(userID: String) -> [SavedConversation] {
        [.init(id: "working-folder-history", userID: userID, provider: .vertexGemini,
               createdAt: .distantPast, updatedAt: .distantPast,
               messages: [.init(role: .user, text: "Conversation from the working folder")])]
    }

    func load(userID: String, conversationID: String) -> SavedConversation? {
        list(userID: userID).first { $0.id == conversationID }
    }

    func save(_ conversation: SavedConversation) throws { throw CocoaError(.fileWriteNoPermission) }
    func delete(userID: String, conversationID: String) throws { throw CocoaError(.fileWriteNoPermission) }
    func deleteAll(userID: String) throws { throw CocoaError(.fileWriteNoPermission) }
    func exportAll() -> [SavedConversation] { list(userID: "storage-test") }
    func replaceAll(_ conversations: [SavedConversation]) throws { throw CocoaError(.fileWriteNoPermission) }
}

private actor ArtifactTestFrames {
    private var continuation: AsyncStream<LiveConversationMachine.TransportFrame>.Continuation?
    private var verifiedShareIdentifier: String?
    private let sharedFixtureFilename = "agent-please-test-\(UUID().uuidString).txt"

    func readSharedFixtureAgain() {
        guard let shareIdentifier = verifiedShareIdentifier else { return }
        yield(.data(Data(#"{"type":"tool_call","name":"read_file","callId":"read-fixture-again","arguments":{"shareId":"\#(shareIdentifier)","path":"\#(sharedFixtureFilename)"}}"#.utf8)))
    }

    func receiveShareIdentifier(_ shareIdentifier: String) {
        yield(.data(Data(#"{"type":"tool_call","name":"write_file","callId":"write-fixture","arguments":{"shareId":"\#(shareIdentifier)","path":"\#(sharedFixtureFilename)","content":"Simulator folder sharing fixture"}}"#.utf8)))
    }

    func receiveFileResponse(_ response: LiveConversationMachine.ToolResponse) {
        guard let payload = try? JSONSerialization.jsonObject(with: Data(response.responseJSON.utf8)) as? [String: Any] else { return }
        if response.callId == "read-fixture-again", payload["error"] as? String == "The requested folder is not shared." {
            yield(.data(Data(#"{"type":"transcript","role":"assistant","text":"Previous share is unavailable"}"#.utf8)))
            return
        }
        guard payload["status"] as? String == "ok", let shareIdentifier = payload["shareId"] as? String else { return }
        switch response.name {
        case "write_file":
            yield(.data(Data(#"{"type":"tool_call","name":"list_files","callId":"list-fixture","arguments":{"shareId":"\#(shareIdentifier)"}}"#.utf8)))
        case "list_files":
            guard let entries = payload["entries"] as? [[String: String]], entries.contains(where: { $0["name"] == sharedFixtureFilename }) else { return }
            yield(.data(Data(#"{"type":"tool_call","name":"read_file","callId":"read-fixture","arguments":{"shareId":"\#(shareIdentifier)","path":"\#(sharedFixtureFilename)"}}"#.utf8)))
        case "read_file" where payload["content"] as? String == "Simulator folder sharing fixture":
            verifiedShareIdentifier = shareIdentifier
            let result = response.callId == "read-fixture-again" ? "Verified shared fixture after reopening" : "Verified shared fixture"
            yield(.data(Data(#"{"type":"transcript","role":"assistant","text":"\#(result)"}"#.utf8)))
        default: break
        }
    }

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
