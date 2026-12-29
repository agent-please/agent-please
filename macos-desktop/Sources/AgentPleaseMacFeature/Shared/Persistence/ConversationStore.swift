import Foundation
import SwiftData

public nonisolated struct ConversationMessage: Codable, Equatable, Hashable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case timestamp
    }

    public let id: String
    public let role: String
    public let text: String
    public let timestamp: Int64

    public init(
        role: String,
        text: String,
        id: String = UUID().uuidString,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? UUID().uuidString
        role = try container.decode(String.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        timestamp = try container.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
    }
}

public nonisolated struct ConversationSummary: Codable, Equatable, Hashable, Identifiable,
    Sendable
{
    private enum CodingKeys: String, CodingKey {
        case id
        case userID = "userId"
        case title
        case provider
        case createdAt
        case updatedAt
        case messageCount
    }

    public let id: String
    public let userID: String
    public let title: String
    public let provider: String?
    public let createdAt: Int64
    public let updatedAt: Int64
    public let messageCount: Int

    public init(
        id: String,
        userID: String,
        title: String,
        provider: String?,
        createdAt: Int64,
        updatedAt: Int64,
        messageCount: Int
    ) {
        self.id = id
        self.userID = userID
        self.title = title
        self.provider = provider
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messageCount = messageCount
    }
}

public nonisolated struct ConversationRecord: Codable, Equatable, Hashable, Identifiable,
    Sendable
{
    private enum CodingKeys: String, CodingKey {
        case id
        case userID = "userId"
        case title
        case provider
        case createdAt
        case updatedAt
        case messages
        case messageCount
    }

    public let id: String
    public let userID: String
    public let title: String
    public let provider: String?
    public let createdAt: Int64
    public let updatedAt: Int64
    public let messages: [ConversationMessage]
    public let messageCount: Int

    public init(
        id: String,
        userID: String,
        provider: String?,
        createdAt: Int64,
        updatedAt: Int64,
        messages: [ConversationMessage]
    ) {
        self.id = id
        self.userID = userID
        let titleSource = messages.first { $0.role == "user" }?.text
            ?? messages.first { $0.role != "tool" }?.text
            ?? "Conversation"
        self.title = String(titleSource.prefix(60))
        self.provider = provider
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.messageCount = messages.count
    }

    public var summary: ConversationSummary {
        ConversationSummary(
            id: id,
            userID: userID,
            title: title,
            provider: provider,
            createdAt: createdAt,
            updatedAt: updatedAt,
            messageCount: messageCount
        )
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        userID = try container.decode(String.self, forKey: .userID)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
        createdAt = try container.decode(Int64.self, forKey: .createdAt)
        updatedAt = try container.decode(Int64.self, forKey: .updatedAt)
        let decodedMessages = try container.decode(
            [ConversationMessage].self,
            forKey: .messages
        )
        messages = decodedMessages
        messageCount = decodedMessages.count
        title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? {
                let titleSource = decodedMessages.first { $0.role == "user" }?.text
                    ?? decodedMessages.first { $0.role != "tool" }?.text
                    ?? "Conversation"
                return String(titleSource.prefix(60))
            }()
    }
}

@Model
public final class StoredConversation {
    public var id: String
    public var userID: String
    public var title: String
    public var provider: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    @Relationship(deleteRule: .cascade)
    public var messages: [StoredConversationMessage]

    public init(
        id: String,
        userID: String,
        title: String,
        provider: String?,
        createdAt: Int64,
        updatedAt: Int64,
        messages: [StoredConversationMessage]
    ) {
        self.id = id
        self.userID = userID
        self.title = title
        self.provider = provider
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

@Model
public final class StoredConversationMessage {
    public var role: String
    public var text: String
    public var position: Int
    public var id: String
    public var timestamp: Int64

    public init(
        role: String,
        text: String,
        position: Int,
        id: String = UUID().uuidString,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.role = role
        self.text = text
        self.position = position
        self.id = id
        self.timestamp = timestamp
    }
}

public protocol ConversationStore: Actor {
    func list(userID: String) async throws -> [ConversationSummary]
    func load(userID: String, conversationID: String) async throws -> ConversationRecord?
    func save(_ conversation: ConversationRecord) async throws
    func delete(userID: String, conversationID: String) async throws
    func deleteAll(userID: String) async throws
    func exportAll() async throws -> [ConversationRecord]
    func replaceAll(_ conversations: [ConversationRecord]) async throws
}

public nonisolated enum StorageLocation: Equatable, Sendable, Codable {
    case managed
    case workingDirectory(URL)
}

public actor DirectoryConversationStore: ConversationStore {
    private struct Metadata: Codable {
        let schemaVersion: Int
        let id: String
        let userId: String
        let title: String
        let provider: String?
        let createdAt: Int64
        let updatedAt: Int64
        let messageCount: Int
    }

    private let rootURL: URL
    private let fileManager = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(rootURL: URL) {
        self.rootURL = rootURL
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    private var conversationsURL: URL {
        rootURL
            .appendingPathComponent("AgentPlease", isDirectory: true)
            .appendingPathComponent("conversations", isDirectory: true)
    }

    public func list(userID: String) async throws -> [ConversationSummary] {
        try readAll()
            .filter { $0.userID == userID }
            .map(\.summary)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func load(
        userID: String,
        conversationID: String
    ) async throws -> ConversationRecord? {
        try readAll().first {
            $0.userID == userID && $0.id == conversationID
        }
    }

    public func save(_ conversation: ConversationRecord) async throws {
        if let existing = try await load(
            userID: conversation.userID,
            conversationID: conversation.id
        ), existing.updatedAt > conversation.updatedAt {
            return
        }
        try write(conversation)
    }

    public func delete(
        userID: String,
        conversationID: String
    ) async throws {
        for url in try conversationDirectories() {
            guard
                let metadata = try readMetadata(from: url),
                metadata.userId == userID,
                metadata.id == conversationID
            else {
                continue
            }
            try fileManager.removeItem(at: url)
        }
    }

    public func deleteAll(userID: String) async throws {
        for url in try conversationDirectories() {
            guard
                let metadata = try readMetadata(from: url),
                metadata.userId == userID
            else {
                continue
            }
            try fileManager.removeItem(at: url)
        }
    }

    public func exportAll() async throws -> [ConversationRecord] {
        try readAll()
    }

    public func replaceAll(_ conversations: [ConversationRecord]) async throws {
        if fileManager.fileExists(atPath: conversationsURL.path) {
            try fileManager.removeItem(at: conversationsURL)
        }
        for conversation in conversations {
            try write(conversation)
        }
    }

    private func conversationDirectories() throws -> [URL] {
        guard fileManager.fileExists(atPath: conversationsURL.path) else {
            return []
        }
        return try fileManager.contentsOfDirectory(
            at: conversationsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
    }

    private func readMetadata(from directory: URL) throws -> Metadata? {
        let url = directory
            .appendingPathComponent(".agent-please", isDirectory: true)
            .appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try decoder.decode(Metadata.self, from: data)
    }

    private func readAll() throws -> [ConversationRecord] {
        try conversationDirectories().compactMap { directory in
            guard
                let metadata = try readMetadata(from: directory),
                let messagesText = try? String(
                    contentsOf: directory
                        .appendingPathComponent(".agent-please", isDirectory: true)
                        .appendingPathComponent("conversation.jsonl"),
                    encoding: .utf8
                )
            else {
                return nil
            }
            let messages = try messagesText
                .split(whereSeparator: \.isNewline)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { line in
                    try decoder.decode(
                        ConversationMessage.self,
                        from: Data(line.utf8)
                    )
                }
            guard messages.count == metadata.messageCount else {
                throw DesktopFeatureError(
                    "The transcript for '\(metadata.title)' is incomplete."
                )
            }
            return ConversationRecord(
                id: metadata.id,
                userID: metadata.userId,
                provider: metadata.provider,
                createdAt: metadata.createdAt,
                updatedAt: metadata.updatedAt,
                messages: messages
            )
        }
    }

    private func write(_ conversation: ConversationRecord) throws {
        try fileManager.createDirectory(
            at: conversationsURL,
            withIntermediateDirectories: true
        )
        let date = Date(
            timeIntervalSince1970: Double(conversation.createdAt) / 1000
        )
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        let timestamp = formatter.string(from: date)
        let slug = conversation.title
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            .prefix(60)
        let baseName = "\(timestamp)-\(slug.isEmpty ? "conversation" : String(slug))"
        var target = try conversationDirectories().first { directory in
            guard
                let metadata = try? readMetadata(from: directory)
            else {
                return false
            }
            return metadata.id == conversation.id
                && metadata.userId == conversation.userID
        }
        if target == nil {
            var name = baseName
            var suffix = 2
            while fileManager.fileExists(
                atPath: conversationsURL.appendingPathComponent(name).path
            ) {
                name = "\(baseName)-\(suffix)"
                suffix += 1
            }
            target = conversationsURL.appendingPathComponent(name)
        }
        guard let target else {
            return
        }
        let metadataDirectory = target.appendingPathComponent(
            ".agent-please",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: metadataDirectory,
            withIntermediateDirectories: true
        )
        let metadata = Metadata(
            schemaVersion: 1,
            id: conversation.id,
            userId: conversation.userID,
            title: conversation.title,
            provider: conversation.provider,
            createdAt: conversation.createdAt,
            updatedAt: conversation.updatedAt,
            messageCount: conversation.messages.count
        )
        try encoder.encode(metadata).write(
            to: metadataDirectory.appendingPathComponent("metadata.json"),
            options: .atomic
        )
        let lineEncoder = JSONEncoder()
        let transcript = try conversation.messages
            .map { message in
                String(decoding: try lineEncoder.encode(message), as: UTF8.self)
            }
            .joined(separator: "\n")
        try Data(
            (transcript.isEmpty ? "" : transcript + "\n").utf8
        ).write(
            to: metadataDirectory.appendingPathComponent("conversation.jsonl"),
            options: .atomic
        )
    }
}

public actor ConversationStorage: ConversationStore {
    private struct HandoffPackage: Codable {
        let manifest: Manifest
    }

    private struct Manifest: Codable {
        let schemaVersion: Int
        let exportedAt: Int64
        let source: String
        let conversations: [ConversationRecord]
        let grants: [Grant]
    }

    private struct Grant: Codable {
        let shareId: String
        let displayName: String
        let requiredForResume: Bool
    }

    private let dataDirectory: URL
    private var store: any ConversationStore
    public private(set) var location: StorageLocation

    public init(
        dataDirectory: URL,
        location: StorageLocation,
        store: any ConversationStore
    ) {
        self.dataDirectory = dataDirectory
        self.location = location
        self.store = store
    }

    public static func live() async throws -> ConversationStorage {
        let dataDirectory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("agent-please", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true
        )
        let location = try loadLocation(from: dataDirectory)
        let store: any ConversationStore
        switch location {
        case .managed:
            store = try SwiftDataConversationStore.live()
        case let .workingDirectory(url):
            store = DirectoryConversationStore(rootURL: url)
        }
        return ConversationStorage(
            dataDirectory: dataDirectory,
            location: location,
            store: store
        )
    }

    public func list(userID: String) async throws -> [ConversationSummary] {
        try await store.list(userID: userID)
    }

    public func load(
        userID: String,
        conversationID: String
    ) async throws -> ConversationRecord? {
        try await store.load(userID: userID, conversationID: conversationID)
    }

    public func save(_ conversation: ConversationRecord) async throws {
        try await store.save(conversation)
    }

    public func delete(
        userID: String,
        conversationID: String
    ) async throws {
        try await store.delete(userID: userID, conversationID: conversationID)
    }

    public func deleteAll(userID: String) async throws {
        try await store.deleteAll(userID: userID)
    }

    public func exportAll() async throws -> [ConversationRecord] {
        try await store.exportAll()
    }

    public func replaceAll(_ conversations: [ConversationRecord]) async throws {
        try await store.replaceAll(conversations)
    }

    public func switchTo(
        _ location: StorageLocation,
        importExisting: Bool
    ) async throws -> (StorageLocation, Int) {
        let target: any ConversationStore
        switch location {
        case .managed:
            target = try SwiftDataConversationStore.live()
        case let .workingDirectory(url):
            target = DirectoryConversationStore(rootURL: url)
        }
        let count: Int
        if importExisting {
            let sourceRecords = try await store.exportAll()
            var targetRecords = try await target.exportAll()
            targetRecords.removeAll { targetRecord in
                sourceRecords.contains {
                    $0.userID == targetRecord.userID && $0.id == targetRecord.id
                }
            }
            targetRecords.append(contentsOf: sourceRecords)
            try await target.replaceAll(targetRecords)
            count = sourceRecords.count
        } else {
            count = try await target.exportAll().count
        }
        store = target
        self.location = location
        try persistLocation(location)
        return (location, count)
    }

    public func exportHandoff(source: String) async throws -> String {
        let package = HandoffPackage(
            manifest: Manifest(
                schemaVersion: 1,
                exportedAt: Int64(Date().timeIntervalSince1970 * 1000),
                source: source,
                conversations: try await exportAll(),
                grants: []
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(package), as: UTF8.self)
    }

    public func importHandoff(_ json: String) async throws -> Int {
        let package: HandoffPackage
        do {
            package = try JSONDecoder().decode(
                HandoffPackage.self,
                from: Data(json.utf8)
            )
        } catch {
            throw DesktopFeatureError("The handoff file is invalid.")
        }
        guard package.manifest.schemaVersion == 1 else {
            throw DesktopFeatureError("The handoff file is invalid.")
        }
        for conversation in package.manifest.conversations {
            guard
                !conversation.id.isEmpty,
                !conversation.userID.isEmpty,
                !conversation.title.isEmpty
            else {
                throw DesktopFeatureError(
                    "The handoff file contains invalid conversations."
                )
            }
        }
        var merged = try await store.exportAll()
        merged.removeAll { existing in
            package.manifest.conversations.contains {
                $0.userID == existing.userID && $0.id == existing.id
            }
        }
        merged.append(contentsOf: package.manifest.conversations)
        try await store.replaceAll(merged)
        return package.manifest.conversations.count
    }

    private func persistLocation(_ location: StorageLocation) throws {
        let data = try JSONEncoder().encode(location)
        try data.write(
            to: dataDirectory.appendingPathComponent("storage-location.json"),
            options: .atomic
        )
    }

    private static func loadLocation(from dataDirectory: URL) throws -> StorageLocation {
        let url = dataDirectory.appendingPathComponent("storage-location.json")
        guard let data = try? Data(contentsOf: url) else {
            return .managed
        }
        return try JSONDecoder().decode(StorageLocation.self, from: data)
    }
}

public actor SwiftDataConversationStore: ConversationStore {
    private let container: ModelContainer
    private let context: ModelContext

    public init(container: ModelContainer) {
        self.container = container
        self.context = ModelContext(container)
    }

    public static func live() throws -> SwiftDataConversationStore {
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("agent-please", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let configuration = ModelConfiguration(
            "AgentPleaseConversations",
            schema: Schema([
                StoredConversation.self,
                StoredConversationMessage.self,
            ]),
            url: directory.appendingPathComponent("conversations.sqlite")
        )
        let container = try ModelContainer(
            for: StoredConversation.self, StoredConversationMessage.self,
            configurations: configuration
        )
        return SwiftDataConversationStore(container: container)
    }

    public func list(userID: String) async throws -> [ConversationSummary] {
        var descriptor = FetchDescriptor<StoredConversation>(
            predicate: #Predicate { conversation in
                conversation.userID == userID
            },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 500
        return try context.fetch(descriptor).map { conversation in
            ConversationSummary(
                id: conversation.id,
                userID: conversation.userID,
                title: conversation.title,
                provider: conversation.provider,
                createdAt: conversation.createdAt,
                updatedAt: conversation.updatedAt,
                messageCount: conversation.messages.count
            )
        }
    }

    public func load(
        userID: String,
        conversationID: String
    ) async throws -> ConversationRecord? {
        let descriptor = FetchDescriptor<StoredConversation>(
            predicate: #Predicate { conversation in
                conversation.userID == userID && conversation.id == conversationID
            }
        )
        guard let conversation = try context.fetch(descriptor).first else {
            return nil
        }
        return ConversationRecord(
            id: conversation.id,
            userID: conversation.userID,
            provider: conversation.provider,
            createdAt: conversation.createdAt,
            updatedAt: conversation.updatedAt,
            messages: conversation.messages
                .sorted { $0.position < $1.position }
                .map {
                    ConversationMessage(
                        role: $0.role,
                        text: $0.text,
                        id: $0.id,
                        timestamp: $0.timestamp
                    )
                }
        )
    }

    public func save(_ conversation: ConversationRecord) async throws {
        let descriptor = FetchDescriptor<StoredConversation>(
            predicate: #Predicate { stored in
                stored.userID == conversation.userID && stored.id == conversation.id
            }
        )
        let existing = try context.fetch(descriptor).first
        if let existing, existing.updatedAt > conversation.updatedAt {
            return
        }
        let storedMessages = conversation.messages.enumerated().map {
            position, message in
            StoredConversationMessage(
                role: message.role,
                text: message.text,
                position: position,
                id: message.id,
                timestamp: message.timestamp
            )
        }
        if let existing {
            existing.title = conversation.title
            existing.provider = conversation.provider
            existing.createdAt = conversation.createdAt
            existing.updatedAt = conversation.updatedAt
            existing.messages.removeAll()
            existing.messages.append(contentsOf: storedMessages)
        } else {
            context.insert(
                StoredConversation(
                    id: conversation.id,
                    userID: conversation.userID,
                    title: conversation.title,
                    provider: conversation.provider,
                    createdAt: conversation.createdAt,
                    updatedAt: conversation.updatedAt,
                    messages: storedMessages
                )
            )
        }
        try context.save()
    }

    public func delete(userID: String, conversationID: String) async throws {
        let descriptor = FetchDescriptor<StoredConversation>(
            predicate: #Predicate { conversation in
                conversation.userID == userID && conversation.id == conversationID
            }
        )
        for conversation in try context.fetch(descriptor) {
            context.delete(conversation)
        }
        try context.save()
    }

    public func deleteAll(userID: String) async throws {
        let descriptor = FetchDescriptor<StoredConversation>(
            predicate: #Predicate { conversation in
                conversation.userID == userID
            }
        )
        for conversation in try context.fetch(descriptor) {
            context.delete(conversation)
        }
        try context.save()
    }

    public func exportAll() async throws -> [ConversationRecord] {
        let descriptor = FetchDescriptor<StoredConversation>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        return try context.fetch(descriptor).map { conversation in
            ConversationRecord(
                id: conversation.id,
                userID: conversation.userID,
                provider: conversation.provider,
                createdAt: conversation.createdAt,
                updatedAt: conversation.updatedAt,
                messages: conversation.messages
                    .sorted { $0.position < $1.position }
                    .map {
                        ConversationMessage(
                            role: $0.role,
                            text: $0.text,
                            id: $0.id,
                            timestamp: $0.timestamp
                        )
                    }
            )
        }
    }

    public func replaceAll(_ conversations: [ConversationRecord]) async throws {
        let descriptor = FetchDescriptor<StoredConversation>()
        for conversation in try context.fetch(descriptor) {
            context.delete(conversation)
        }
        for conversation in conversations {
            try await save(conversation)
        }
        try context.save()
    }
}
