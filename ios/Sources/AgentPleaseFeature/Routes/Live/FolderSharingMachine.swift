import Foundation
import Observation

@MainActor
@Observable
public final class FolderSharingController {
    public private(set) var grants: [FolderSharingMachine.SharedFolder] = []
    public private(set) var errorMessage: String?
    public private(set) var operationCount = 0

    private let machine: FolderSharingMachine

    public init(
        onToolResponse: @escaping @Sendable (
            LiveConversationMachine.ToolResponse
        ) -> Void
    ) {
        machine = FolderSharingMachine(
            onToolResponse: onToolResponse
        )
    }

    public func send(_ event: FolderSharingMachine.Event) {
        Task {
            await machine.sendAndSettle(event)
            await refresh()
        }
    }

    public func share(url: URL) {
        send(.folderPicked(url))
    }

    private func refresh() async {
        let snapshot = await machine.snapshot
        grants = snapshot.grants.map(\.folder)
        errorMessage = snapshot.errorMessage
        operationCount = snapshot.operationCount
    }
}

public actor FolderSharingMachine {
    public nonisolated struct SharedFolder: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct ActiveGrant: Equatable, Sendable {
        public let folder: SharedFolder
        public let bookmark: Data

        public init(folder: SharedFolder, bookmark: Data) {
            self.folder = folder
            self.bookmark = bookmark
        }
    }

    public nonisolated struct Snapshot: Equatable, Sendable {
        public let grants: [ActiveGrant]
        public let pendingFolder: URL?
        public let pendingToolCall: ToolCall?
        public let errorMessage: String?
        public let operationCount: Int

        public static func == (
            lhs: Snapshot,
            rhs: Snapshot
        ) -> Bool {
            lhs.grants == rhs.grants &&
                lhs.pendingFolder == rhs.pendingFolder &&
                lhs.pendingToolCall == rhs.pendingToolCall &&
                lhs.errorMessage == rhs.errorMessage &&
                lhs.operationCount == rhs.operationCount
        }
    }

    public nonisolated enum Event: Sendable {
        case shareRequested
        case folderPicked(URL)
        case pickerFailed(String)
        case permissionCompleted(URL, Bool)
        case permissionFailed(URL, String)
        case released(String)
        case conversationEnded
        case toolCallReceived(ToolCall)
        case toolCompleted(ToolCall)
        case toolFailed(ToolCall, String)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case pickFolder
        case requestPermission(URL)
        case executeTool(ToolCall, [ActiveGrant])
    }

    public nonisolated struct ToolCall: Equatable, Sendable {
        public let name: String
        public let callId: String
        public let contentId: String?
        public let shareId: String
        public let path: String?
        public let content: String?

        public init(
            name: String,
            callId: String,
            contentId: String?,
            shareId: String,
            path: String?,
            content: String?
        ) {
            self.name = name
            self.callId = callId
            self.contentId = contentId
            self.shareId = shareId
            self.path = path
            self.content = content
        }
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?

        public init(state: State, effect: Effect? = nil) {
            self.state = state
            self.effect = effect
        }
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case choosingFolder
        case requestingPermission
        case executingTool
    }

    public nonisolated struct Actors: Sendable {
        public var pickFolder: @Sendable () async throws -> URL?
        public var requestPermission: @Sendable (URL) async throws -> Bool
        public var executeTool: @Sendable (
            ToolCall,
            [ActiveGrant]
        ) async -> [String: Any]
        public var resolveBookmark: @Sendable (Data) -> URL?
        public var saveBookmark: @Sendable (URL) -> Data?

        public init(
            pickFolder: @escaping @Sendable () async throws -> URL?,
            requestPermission: @escaping @Sendable (URL) async throws -> Bool,
            executeTool: @escaping @Sendable (
                ToolCall,
                [ActiveGrant]
            ) async -> [String: Any],
            resolveBookmark: @escaping @Sendable (Data) -> URL?,
            saveBookmark: @escaping @Sendable (URL) -> Data?
        ) {
            self.pickFolder = pickFolder
            self.requestPermission = requestPermission
            self.executeTool = executeTool
            self.resolveBookmark = resolveBookmark
            self.saveBookmark = saveBookmark
        }
    }

    public private(set) var snapshot = Snapshot(
        grants: [],
        pendingFolder: nil,
        pendingToolCall: nil,
        errorMessage: nil,
        operationCount: 0
    )
    private let actors: Actors
    private let onToolResponse: @Sendable (
        LiveConversationMachine.ToolResponse
    ) -> Void
    private var effectTask: Task<Void, Never>?
    private var effectGeneration = 0

    public init(
        actors: Actors,
        onToolResponse: @escaping @Sendable (
            LiveConversationMachine.ToolResponse
        ) -> Void
    ) {
        self.actors = actors
        self.onToolResponse = onToolResponse
    }

    public init(
        onToolResponse: @escaping @Sendable (
            LiveConversationMachine.ToolResponse
        ) -> Void
    ) {
        actors = .live
        self.onToolResponse = onToolResponse
    }

    public func send(_ event: Event) {
        effectTask?.cancel()
        emit(event)
    }

    public func sendAndSettle(_ event: Event) async {
        effectTask?.cancel()
        emit(event)
        var observedGeneration = effectGeneration
        while let task = effectTask {
            await task.value
            if observedGeneration == effectGeneration {
                break
            }
            observedGeneration = effectGeneration
        }
    }

    private func emit(_ event: Event) {
        let transition = Self.transition(from: snapshot, on: event)
        snapshot = Snapshot(
            grants: transition.grants,
            pendingFolder: transition.pendingFolder,
            pendingToolCall: transition.pendingToolCall,
            errorMessage: transition.errorMessage,
            operationCount: transition.operationCount
        )
        effectGeneration &+= 1
        if let effect = transition.effect {
            effectTask = Task {
                await run(effect)
            }
        } else {
            effectTask = nil
        }
    }

    public static func transition(
        from snapshot: Snapshot,
        on event: Event
    ) -> (
        grants: [ActiveGrant],
        pendingFolder: URL?,
        pendingToolCall: ToolCall?,
        errorMessage: String?,
        operationCount: Int,
        effect: Effect?
    ) {
        var grants = snapshot.grants
        var pendingFolder = snapshot.pendingFolder
        var pendingToolCall = snapshot.pendingToolCall
        var errorMessage = snapshot.errorMessage
        var operationCount = snapshot.operationCount
        var effect: Effect?

        switch event {
        case .shareRequested:
            effect = .pickFolder
        case let .folderPicked(url):
            pendingFolder = url
            effect = .requestPermission(url)
        case let .pickerFailed(message):
            errorMessage = message
        case let .permissionCompleted(_, accessible):
            if accessible {
                pendingFolder = nil
            } else {
                errorMessage = "Read and write access is required."
                pendingFolder = nil
            }
        case let .permissionFailed(_, message):
            errorMessage = message
            pendingFolder = nil
        case let .released(shareId):
            grants.removeAll { $0.folder.id == shareId }
        case .conversationEnded:
            grants = []
            pendingFolder = nil
            pendingToolCall = nil
            operationCount = 0
            errorMessage = nil
        case let .toolCallReceived(call):
            pendingToolCall = call
            effect = .executeTool(call, grants)
        case .toolCompleted:
            pendingToolCall = nil
            operationCount += 1
            errorMessage = nil
        case let .toolFailed(_, message):
            pendingToolCall = nil
            errorMessage = message
        }

        _ = snapshot

        return (
            grants,
            pendingFolder,
            pendingToolCall,
            errorMessage,
            operationCount,
            effect
        )
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case .pickFolder:
            do {
                if let url = try await actors.pickFolder() {
                    emit(.folderPicked(url))
                } else {
                    emit(.pickerFailed("The folder picker was cancelled."))
                }
            } catch {
                emit(.pickerFailed(error.localizedDescription))
            }
        case let .requestPermission(url):
            do {
                let accessible = try await actors.requestPermission(url)
                guard !Task.isCancelled, snapshot.pendingFolder == url else { return }
                if accessible, let bookmark = actors.saveBookmark(url) {
                    let folder = SharedFolder(
                        id: "folder-\(UUID().uuidString)",
                        name: url.lastPathComponent
                    )
                    snapshot = Snapshot(
                        grants: snapshot.grants + [
                            ActiveGrant(folder: folder, bookmark: bookmark)
                        ],
                        pendingFolder: nil,
                        pendingToolCall: snapshot.pendingToolCall,
                        errorMessage: nil,
                        operationCount: snapshot.operationCount
                    )
                    emit(.permissionCompleted(url, true))
                } else {
                    emit(.permissionCompleted(url, false))
                }
            } catch {
                guard !Task.isCancelled, snapshot.pendingFolder == url else { return }
                emit(.permissionFailed(url, error.localizedDescription))
            }
        case let .executeTool(call, grants):
            let response = await actors.executeTool(call, grants)
            guard !Task.isCancelled, snapshot.pendingToolCall == call else { return }
            if response["status"] as? String == "ok" {
                emit(.toolCompleted(call))
            } else {
                emit(
                    .toolFailed(
                        call,
                        response["error"] as? String
                            ?? "The file operation failed."
                    )
                )
            }
            let data =
                (try? JSONSerialization.data(withJSONObject: response))
                ?? Data("{} ".utf8)
            onToolResponse(
                LiveConversationMachine.ToolResponse(
                    name: call.name,
                    callId: call.callId,
                    contentId: call.contentId,
                    responseJSON: String(decoding: data, as: UTF8.self)
                )
            )
        }
    }
}

public extension FolderSharingMachine.Actors {
    static let live = FolderSharingMachine.Actors(
        pickFolder: {
            nil
        },
        requestPermission: { url in
            guard url.startAccessingSecurityScopedResource() else { return false }
            url.stopAccessingSecurityScopedResource()
            return true
        },
        executeTool: { call, grants in
            guard let grant = grants.first(where: {
                $0.folder.id == call.shareId
            }) else {
                return [
                    "status": "error",
                    "error": "The requested folder is not shared."
                ]
            }
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: grant.bookmark,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else {
                return [
                    "status": "error",
                    "error": "The shared folder is no longer available."
                ]
            }
            guard url.startAccessingSecurityScopedResource() else {
                return ["status": "error", "error": "Access to the shared folder was lost."]
            }
            defer { url.stopAccessingSecurityScopedResource() }
            let fileManager = FileManager.default
            let path = call.path ?? ""
            let components = path
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty }
            guard !components.contains(where: {
                $0 == "." || $0 == ".." || $0.contains("\\")
            }) else {
                return [
                    "status": "error",
                    "error": "The path must stay inside the shared folder."
                ]
            }
            var target = url
            for component in components {
                target = target.appendingPathComponent(component)
            }

            switch call.name {
            case "list_files":
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(
                    atPath: target.path,
                    isDirectory: &isDirectory
                ),
                      isDirectory.boolValue
                else {
                    return [
                        "status": "error",
                        "error": "The requested path is not a directory."
                    ]
                }
                let contents: [URL]
                do {
                    contents = try fileManager.contentsOfDirectory(
                        at: target,
                        includingPropertiesForKeys: [.isDirectoryKey]
                    )
                } catch {
                    return ["status": "error", "error": error.localizedDescription]
                }
                let entries = contents.map { entry -> [String: Any] in
                    let values = try? entry.resourceValues(
                        forKeys: [.isDirectoryKey]
                    )
                    return [
                        "name": entry.lastPathComponent,
                        "kind": values?.isDirectory == true
                            ? "directory"
                            : "file"
                    ]
                }
                return [
                    "status": "ok",
                    "shareId": call.shareId,
                    "path": path,
                    "entries": entries
                ]
            case "read_file":
                guard let data = try? Data(contentsOf: target),
                      let content = String(data: data, encoding: .utf8)
                else {
                    return [
                        "status": "error",
                        "error": "The requested file could not be read."
                    ]
                }
                return [
                    "status": "ok",
                    "shareId": call.shareId,
                    "path": path,
                    "content": content
                ]
            case "write_file":
                guard let content = call.content else {
                    return [
                        "status": "error",
                        "error": "Text content is required."
                    ]
                }
                do {
                    try fileManager.createDirectory(
                        at: target.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try content.write(
                        to: target,
                        atomically: true,
                        encoding: .utf8
                    )
                    return [
                        "status": "ok",
                        "shareId": call.shareId,
                        "path": path,
                        "bytesWritten": content.utf8.count
                    ]
                } catch {
                    return [
                        "status": "error",
                        "error": error.localizedDescription
                    ]
                }
            case "create_directory":
                do {
                    try fileManager.createDirectory(
                        at: target,
                        withIntermediateDirectories: true
                    )
                    return [
                        "status": "ok",
                        "shareId": call.shareId,
                        "path": path
                    ]
                } catch {
                    return [
                        "status": "error",
                        "error": error.localizedDescription
                    ]
                }
            case "delete_path":
                do {
                    try fileManager.removeItem(at: target)
                    return [
                        "status": "ok",
                        "shareId": call.shareId,
                        "path": path
                    ]
                } catch {
                    return [
                        "status": "error",
                        "error": error.localizedDescription
                    ]
                }
            default:
                return [
                    "status": "error",
                    "error": "The file tool is not supported."
                ]
            }
        },
        resolveBookmark: { data in
            var stale = false
            return try? URL(
                resolvingBookmarkData: data,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        },
        saveBookmark: { url in
            guard url.startAccessingSecurityScopedResource() else { return nil }
            defer { url.stopAccessingSecurityScopedResource() }
            return try? url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
    )
}