import AgentPleaseFeature
import Foundation
import SwiftUI

struct ContentView: View {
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
                id: "storage-test", name: "Storage Test", displayName: "Storage Test"
            )
            let artifactTest = ProcessInfo.processInfo.arguments.contains("--artifact-ui-test")
            let storage = ConversationStorageController(actors: .init(
                loadLocation: { .managed }, saveLocation: { _ in }, loadWorkingDirectory: { nil },
                saveWorkingDirectory: { _ in }, clearWorkingDirectory: {},
                createManagedStore: { ManagedConversationStore.shared },
                createDirectoryStore: { DirectoryConversationStore(rootURL: $0) },
                requestPermission: { _ in false }
            ))
            let conversation = LiveConversationMachine.Session(
                id: "artifact-test", provider: .vertexGemini,
                transport: .relayWebSocket(URL(string: "wss://example.invalid")!),
                conversationID: "artifact-test"
            )
            let liveMachine = LiveConversationMachine(
                userID: user.id, state: .listening(conversation), actors: .init(), conversationStorage: storage
            )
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
                conversationStorage: artifactTest ? storage : nil
            )
            .safeAreaInset(edge: .top) {
                if artifactTest {
                    Button("Request test artifact") {
                        liveMachine.send(.transportFrame(sessionID: conversation.id, .data(Data(
                            #"{"type":"tool_call","name":"save_artifact","callId":"artifact-test","arguments":{"filename":"notes.md","content":"Test artifact"}}"#.utf8
                        ))))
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
