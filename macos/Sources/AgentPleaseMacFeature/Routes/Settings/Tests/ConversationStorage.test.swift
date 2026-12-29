import Foundation
import Testing

@testable import AgentPleaseMacFeature

private func record() -> ConversationRecord {
    ConversationRecord(
        id: "conversation-1",
        userID: "user-1",
        provider: "vertex-gemini",
        createdAt: 1_000,
        updatedAt: 2_000,
        messages: [
            ConversationMessage(
                role: "user",
                text: "Plan a quiet weekend",
                id: "message-1",
                timestamp: 1_500
            ),
            ConversationMessage(
                role: "assistant",
                text: "Here is a calm two-day plan.",
                id: "message-2",
                timestamp: 1_600
            )
        ]
    )
}

@Test
func directoryStorageRoundTripsMessagesAndHandoff() async throws {
    let sourceDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let targetDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: sourceDirectory)
        try? FileManager.default.removeItem(at: targetDirectory)
    }
    try FileManager.default.createDirectory(
        at: sourceDirectory,
        withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
        at: targetDirectory,
        withIntermediateDirectories: true
    )

    let sourceStore = DirectoryConversationStore(rootURL: sourceDirectory)
    let source = ConversationStorage(
        dataDirectory: sourceDirectory,
        location: .workingDirectory(sourceDirectory),
        store: sourceStore
    )
    let original = record()
    do {
        try await source.save(original)
    } catch {
        Issue.record("save failed: \(error)")
        return
    }
    let loaded: ConversationRecord?
    do {
        loaded = try await source.load(
            userID: "user-1",
            conversationID: "conversation-1"
        )
    } catch {
        Issue.record("load failed: \(error)")
        return
    }
    #expect(loaded == original)

    let json: String
    do {
        json = try await source.exportHandoff(source: "macos")
    } catch {
        Issue.record("export failed: \(error)")
        return
    }
    let package = try JSONSerialization.jsonObject(with: Data(json.utf8))
        as? [String: Any]
    let manifest = package?["manifest"] as? [String: Any]
    let exported = (manifest?["conversations"] as? [[String: Any]])?.first
    let exportedMessages = exported?["messages"] as? [[String: Any]]
    #expect(manifest?["source"] as? String == "macos")
    #expect(exported?["messageCount"] as? Int == 2)
    #expect(exportedMessages?.first?["id"] as? String == "message-1")
    #expect(exportedMessages?.first?["timestamp"] as? Int == 1_500)

    let target = ConversationStorage(
        dataDirectory: targetDirectory,
        location: .workingDirectory(targetDirectory),
        store: DirectoryConversationStore(rootURL: targetDirectory)
    )
    let count = try await target.importHandoff(json)
    #expect(count == 1)
    let imported = try await target.load(
        userID: "user-1",
        conversationID: "conversation-1"
    )
    #expect(imported == original)
}

@Test
func handoffImportsWebAndLegacyConversationShapes() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
    )
    let storage = ConversationStorage(
        dataDirectory: directory,
        location: .workingDirectory(directory),
        store: DirectoryConversationStore(rootURL: directory)
    )
    let json = """
    {
      "manifest": {
        "schemaVersion": 1,
        "exportedAt": 2000,
        "source": "web",
        "grants": [],
        "conversations": [
          {
            "id": "web-conversation",
            "userId": "user-1",
            "title": "Web conversation",
            "provider": "vertex-gemini",
            "createdAt": 1000,
            "updatedAt": 2000,
            "messageCount": 1,
            "messages": [
              {
                "id": "web-message",
                "role": "user",
                "text": "Hello from the web",
                "timestamp": 1500
              }
            ]
          },
          {
            "id": "legacy-conversation",
            "userId": "user-1",
            "title": "Legacy conversation",
            "provider": null,
            "createdAt": 1000,
            "updatedAt": 2000,
            "messages": [
              {
                "role": "user",
                "text": "Hello from an older desktop"
              }
            ]
          }
        ]
      }
    }
    """
    try await storage.save(
        ConversationRecord(
            id: "existing",
            userID: "user-1",
            provider: nil,
            createdAt: 1_000,
            updatedAt: 3_000,
            messages: [
                ConversationMessage(role: "user", text: "Keep me")
            ]
        )
    )
    let count = try await storage.importHandoff(json)
    #expect(count == 2)
    let existing = try await storage.load(
        userID: "user-1",
        conversationID: "existing"
    )
    #expect(existing?.messages.first?.text == "Keep me")
    let web = try await storage.load(
        userID: "user-1",
        conversationID: "web-conversation"
    )
    #expect(web?.messages.first?.id == "web-message")
    #expect(web?.messageCount == 1)
    let legacy = try await storage.load(
        userID: "user-1",
        conversationID: "legacy-conversation"
    )
    #expect(legacy?.messages.first?.id.isEmpty == false)
    #expect(legacy?.messageCount == 1)
}

@Test
func directoryStorageRejectsInvalidHandoff() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
    )
    let storage = ConversationStorage(
        dataDirectory: directory,
        location: .workingDirectory(directory),
        store: DirectoryConversationStore(rootURL: directory)
    )

    await #expect(throws: DesktopFeatureError.self) {
        try await storage.importHandoff("{\"manifest\":{\"schemaVersion\":2}}")
    }
}