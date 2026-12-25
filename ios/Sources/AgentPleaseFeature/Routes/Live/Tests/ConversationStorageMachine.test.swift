import Foundation
import Testing
@testable import AgentPleaseFeature

@MainActor
struct ConversationStorageMachineTests {
    private actor MemoryStore: ConversationStore {
        private var conversations: [SavedConversation]

        init(_ conversations: [SavedConversation] = []) {
            self.conversations = conversations
        }

        func list(userID: String) -> [SavedConversation] {
            conversations
                .filter { $0.userID == userID }
                .sorted { $0.updatedAt > $1.updatedAt }
        }

        func load(
            userID: String,
            conversationID: String
        ) -> SavedConversation? {
            conversations.first {
                $0.userID == userID && $0.id == conversationID
            }
        }

        func save(_ conversation: SavedConversation) {
            conversations.removeAll {
                $0.userID == conversation.userID &&
                    $0.id == conversation.id
            }
            conversations.append(conversation)
        }

        func delete(
            userID: String,
            conversationID: String
        ) {
            conversations.removeAll {
                $0.userID == userID && $0.id == conversationID
            }
        }

        func deleteAll(userID: String) {
            conversations.removeAll { $0.userID == userID }
        }

        func exportAll() -> [SavedConversation] {
            conversations
        }

        func replaceAll(_ conversations: [SavedConversation]) {
            self.conversations = conversations
        }
    }

    private struct Environment: ConversationStorageMachineEnvironment {
        var location: ConversationStorageMachine.StorageLocation = .managed
        var bookmark: URL?

        var loadLocation: @Sendable () -> ConversationStorageMachine.StorageLocation {
            { location }
        }

        var saveLocation: @Sendable (ConversationStorageMachine.StorageLocation) -> Void {
            { _ in }
        }

        var loadWorkingDirectory: @Sendable () -> URL? {
            { bookmark }
        }

        var saveWorkingDirectory: @Sendable (URL) throws -> Void {
            { _ in }
        }
        var clearWorkingDirectory: @Sendable () -> Void {
            {}
        }
    }

    private func conversation(_ id: String) -> SavedConversation {
        SavedConversation(
            id: id,
            userID: "user-id",
            provider: .vertexGemini,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            messages: [
                LiveConversationMachine.Transcript(
                    role: .user,
                    text: "Hello"
                )
            ]
        )
    }

    @Test func restoresManagedStorageWithoutAPicker() async {
        let machine = ConversationStorageMachine(
            actors: ConversationStorageMachine.Actors(
                environment: Environment(),
                createManagedStore: { MemoryStore() },
                createDirectoryStore: { _ in MemoryStore() },
                requestPermission: { _ in false }
            )
        )

        await machine.sendAndSettle(.appeared)
        #expect(await machine.snapshot.state == .managed)
        #expect(await machine.snapshot.location == .managed)
    }

    @Test func migratesManagedConversationsIntoWorkingDirectory() async throws {
        let source = MemoryStore([conversation("one")])
        let target = MemoryStore()
        let root = URL(fileURLWithPath: "/tmp/project")
        let machine = ConversationStorageMachine(
            actors: ConversationStorageMachine.Actors(
                environment: Environment(),
                createManagedStore: { source },
                createDirectoryStore: { _ in target },
                requestPermission: { _ in true }
            )
        )

        await machine.sendAndSettle(.appeared)
        await machine.sendAndSettle(
            .workingDirectorySelectionRequested
        )
        #expect(await machine.snapshot.state == .choosingWorkingDirectory)
        #expect(await target.exportAll().isEmpty)
        await machine.sendAndSettle(.workingDirectoryPickerCancelled)
        #expect(await machine.snapshot.state == .managed)
        #expect(await machine.snapshot.errorMessage == nil)
        await machine.sendAndSettle(.workingDirectorySelectionRequested)
        await machine.sendAndSettle(.workingDirectorySelected(root))
        #expect(await machine.snapshot.state == .workingDirectory(name: "project"))
        #expect(await target.exportAll().count == 1)
        #expect(await source.exportAll().isEmpty)
    }

    @Test func permissionLossDoesNotExposeManagedStorage() async {
        let root = URL(fileURLWithPath: "/tmp/project")
        let machine = ConversationStorageMachine(
            actors: ConversationStorageMachine.Actors(
                environment: Environment(
                    location: .workingDirectory(name: "project"),
                    bookmark: root
                ),
                createManagedStore: { MemoryStore() },
                createDirectoryStore: { _ in MemoryStore() },
                requestPermission: { _ in false }
            )
        )

        await machine.sendAndSettle(.appeared)
        #expect(
            await machine.snapshot.state
                == .permissionRequired(name: "project")
        )
        #expect(await machine.snapshot.activeStore == nil)
    }

    @Test func bookmarkFailureKeepsManagedStorageAndConversations() async {
        let source = MemoryStore([conversation("one")])
        let machine = ConversationStorageMachine(
            actors: .init(
                loadLocation: { .managed },
                saveLocation: { _ in Issue.record("Should not switch stores") },
                loadWorkingDirectory: { nil },
                saveWorkingDirectory: { _ in throw CocoaError(.fileWriteNoPermission) },
                clearWorkingDirectory: {},
                createManagedStore: { source },
                createDirectoryStore: { _ in MemoryStore() },
                requestPermission: { _ in true }
            )
        )

        await machine.sendAndSettle(.appeared)
        await machine.sendAndSettle(.workingDirectorySelectionRequested)
        await machine.sendAndSettle(.workingDirectorySelected(URL(fileURLWithPath: "/tmp/project")))
        #expect(await machine.snapshot.state == .managed)
        #expect(await machine.snapshot.errorMessage != nil)
        #expect(await source.exportAll().count == 1)
    }

    @Test func migratesToDiskAndReadsBackTheTranscriptFromAFreshStore() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = conversation("one")
        let source = ManagedConversationStore(fileURL: root.appendingPathComponent("managed.json"))
        try await source.save(saved)
        let machine = ConversationStorageMachine(
            actors: .init(
                environment: Environment(),
                createManagedStore: { source },
                createDirectoryStore: { DirectoryConversationStore(appOwnedDirectory: $0) },
                requestPermission: { _ in true }
            )
        )

        await machine.sendAndSettle(.appeared)
        await machine.sendAndSettle(.workingDirectorySelectionRequested)
        await machine.sendAndSettle(.workingDirectorySelected(root))
        #expect(await machine.snapshot.state == .workingDirectory(name: root.lastPathComponent))
        #expect(await machine.snapshot.errorMessage == nil)
        let reopenedStore = DirectoryConversationStore(appOwnedDirectory: root)
        let restored = try #require(try await reopenedStore.load(userID: saved.userID, conversationID: saved.id))
        #expect(restored.createdAt == saved.createdAt)
        #expect(restored.updatedAt == saved.updatedAt)
        #expect(restored.messages.map(\.text) == saved.messages.map(\.text))
        #expect(restored.messages.map(\.id) == saved.messages.map(\.id))
        #expect(try await source.exportAll().isEmpty)
    }
}

@MainActor
struct FolderSharingMachineTests {
    @Test func sharesFolderAndForgetsItWhenConversationEnds() async throws {
        let root = URL(fileURLWithPath: "/tmp/project")
        let actors = FolderSharingMachine.Actors(
            pickFolder: { root },
            requestPermission: { _ in true },
            executeTool: { _, _ in ["status": "ok"] },
            resolveBookmark: { _ in root },
            saveBookmark: { _ in Data("bookmark".utf8) }
        )
        let machine = FolderSharingMachine(
            actors: actors,
            onToolResponse: { _ in }
        )

        await machine.sendAndSettle(.shareRequested)
        #expect(await machine.snapshot.grants.count == 1)

        await machine.sendAndSettle(.conversationEnded)
        #expect(await machine.snapshot.grants.isEmpty)
    }

    @Test func executesToolsThroughSharedFolderGrants() async throws {
        let root = URL(fileURLWithPath: "/tmp/project")
        let response = LockedBox<String>("")
        let actors = FolderSharingMachine.Actors(
            pickFolder: { root },
            requestPermission: { _ in true },
            executeTool: { call, grants in
                [
                    "status": "ok",
                    "shareId": grants.first?.folder.id ?? "",
                    "path": call.path ?? ""
                ]
            },
            resolveBookmark: { _ in root },
            saveBookmark: { _ in Data("bookmark".utf8) }
        )
        let machine = FolderSharingMachine(
            actors: actors,
            onToolResponse: { toolResponse in
                response.value = toolResponse.responseJSON
            }
        )

        await machine.sendAndSettle(.shareRequested)
        let shareId = try #require(
            await machine.snapshot.grants.first?.folder.id
        )
        await machine.sendAndSettle(
            .toolCallReceived(
                FolderSharingMachine.ToolCall(
                    name: "read_file",
                    callId: "call-1",
                    contentId: nil,
                    shareId: shareId,
                    path: "note.txt",
                    content: nil
                )
            )
        )
        #expect(await machine.snapshot.operationCount == 1)
        #expect(response.value?.contains(shareId) == true)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    var value: Value?

    init(_ value: Value?) {
        self.value = value
    }
}

@MainActor
struct ConversationHandoffMachineTests {
    @Test func exportsAndImportsVersionedManifest() async throws {
        let managed = ManagedConversationStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
        )
        try await managed.save(
            SavedConversation(
                id: "conversation",
                userID: "user-id",
                provider: .vertexGemini,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                messages: [
                    LiveConversationMachine.Transcript(
                        role: .user,
                        text: "Hello"
                    )
                ]
            )
        )
        let storageController = ConversationStorageController(
            actors: ConversationStorageMachine.Actors(
                environment: PlatformConversationStorageEnvironment(),
                createManagedStore: { managed },
                createDirectoryStore: { _ in managed },
                requestPermission: { _ in true }
            )
        )
        await storageController.sendAndSettle(.appeared)

        let handoff = ConversationHandoffMachine(
            storageController: storageController
        )
        await handoff.sendAndSettle(.exportRequested)
        let package = try #require(await handoff.snapshot.exported)
        #expect(package.manifest.schemaVersion == 1)
        #expect(package.manifest.conversations.count == 1)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        await handoff.sendAndSettle(
            .importRequested(try encoder.encode(package))
        )
        #expect(
            await handoff.snapshot.errorMessage == nil
        )
        let finalSnapshot = await handoff.snapshot
        #expect(finalSnapshot.state == .imported)
        #expect(finalSnapshot.importedConversationCount == 1)
    }
}
