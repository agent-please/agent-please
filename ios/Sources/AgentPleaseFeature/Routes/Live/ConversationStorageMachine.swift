import Foundation
import Observation

@MainActor
@Observable
public final class ConversationStorageController {
    public private(set) var state: ConversationStorageMachine.State = .restoring
    public private(set) var location:
        ConversationStorageMachine.StorageLocation = .managed
    public private(set) var activeStore: ConversationStore?
    public private(set) var errorMessage: String?
    public private(set) var artifactPrompt: ConversationStorageMachine.ArtifactPrompt?

    private let machine: ConversationStorageMachine

    public init(actors: ConversationStorageMachine.Actors) {
        machine = ConversationStorageMachine(actors: actors)
    }

    public func send(_ event: ConversationStorageMachine.Event) {
        Task {
            await machine.sendAndSettle(event)
            await refresh()
        }
    }

    public func activeStoreSnapshot() async -> ConversationStore? {
        await machine.snapshot.activeStore
    }

    public func persist(_ conversation: SavedConversation) async throws {
        try await machine.persist(conversation)
    }

    public func sendAndSettle(
        _ event: ConversationStorageMachine.Event
    ) async {
        await machine.sendAndSettle(event)
        await refresh()
    }

    private func refresh() async {
        let snapshot = await machine.snapshot
        state = snapshot.state
        location = snapshot.location
        activeStore = snapshot.activeStore
        errorMessage = snapshot.errorMessage
        artifactPrompt = snapshot.artifactState.prompt
    }
}

public actor ConversationStorageMachine {
    public nonisolated static let artifactToolName = "save_artifact"
    public nonisolated static let artifactToolDescription =
        "Save a UTF-8 artifact in the current conversation’s working folder. Call only when the user requested a file. If the folder has not been configured, the app will ask the user for access. Do not claim the file was saved unless this tool succeeds."
    public nonisolated static let updateArtifactToolName = "update_artifact"
    public nonisolated static let updateArtifactToolDescription =
        "Replace the complete UTF-8 contents of an existing artifact in the current conversation only when the user requests a change. Provide its filename, not a path. Use save_artifact to create a new file."

    public nonisolated struct ArtifactRequest: Sendable {
        public let sessionIdentifier: String
        public let call: LiveConversationMachine.ToolCall
        public let conversation: SavedConversation
        public let respond: @Sendable (LiveConversationMachine.ToolResponse) -> Void
    }

    public nonisolated enum ArtifactPrompt: Equatable, Sendable {
        case choose(filename: String)
        case reconnect(filename: String, folderName: String)

        var action: String {
            switch self {
            case .choose: "Choose working folder"
            case .reconnect: "Reconnect working folder"
            }
        }

        var message: String {
            switch self {
            case let .choose(filename):
                "Agent P wants to save \(filename). Choosing a working folder also moves your saved conversations there."
            case let .reconnect(filename, folderName):
                "Agent P wants to save \(filename). Reconnect \(folderName) to save it in this conversation’s artifacts folder."
            }
        }
    }

    public nonisolated struct ArtifactSave: Sendable {
        let request: ArtifactRequest
        let filename: String
        let content: String
    }

    public nonisolated enum ArtifactState: Sendable {
        case idle
        case waitingForStorage(ArtifactSave)
        case awaitingPermission(ArtifactSave, ArtifactPrompt)
        case pickingFolder(ArtifactSave)
        case saving(ArtifactSave)

        var prompt: ArtifactPrompt? {
            if case let .awaitingPermission(_, prompt) = self { return prompt }
            return nil
        }

        var pending: ArtifactSave? {
            switch self {
            case .idle: nil
            case let .waitingForStorage(save), let .awaitingPermission(save, _),
                 let .pickingFolder(save), let .saving(save): save
            }
        }
    }

    public nonisolated enum ArtifactResult: Sendable {
        case saved(String)
        case cancelled
        case permissionRequired
        case error(String)
    }

    public nonisolated enum ArtifactEffect: Sendable {
        case write(ArtifactSave, DirectoryConversationStore)
        case respond(ArtifactRequest, ArtifactResult)
        case cancelWrite
    }

    public nonisolated struct Snapshot: Equatable, Sendable {
        public let state: State
        public let location: StorageLocation
        public let activeStore: ConversationStore?
        public let errorMessage: String?
        public let pendingWorkingDirectory: URL?
        public let artifactState: ArtifactState

        public static func == (
            lhs: Snapshot,
            rhs: Snapshot
        ) -> Bool {
            lhs.state == rhs.state &&
                lhs.location == rhs.location &&
                lhs.errorMessage == rhs.errorMessage &&
                lhs.artifactState.prompt == rhs.artifactState.prompt
        }
    }

    public nonisolated enum StorageLocation: Equatable, Sendable {
        case managed
        case workingDirectory(name: String)
    }

    public nonisolated enum State: Equatable, Sendable {
        case restoring
        case managed
        case choosingWorkingDirectory
        case choosingArtifactWorkingDirectory
        case migratingToWorkingDirectory
        case workingDirectory(name: String)
        case permissionRequired(name: String)
        case reconnectingWorkingDirectory(name: String)
        case migratingToManaged
        case confirmingManagedReset(name: String)
        case resettingManaged
    }

    public nonisolated enum Event: Sendable {
        case appeared
        case workingDirectorySelectionRequested
        case workingDirectorySelected(URL)
        case workingDirectoryPermissionRequested
        case useManagedRequested
        case managedResetConfirmed
        case managedResetCancelled
        case restoreCompleted(
            location: StorageLocation,
            store: ConversationStore?
        )
        case workingDirectoryPickerCancelled
        case workingDirectoryPickerFailed(String)
        case workingDirectoryMigrationCompleted(
            name: String,
            store: ConversationStore,
            migratedCount: Int
        )
        case workingDirectoryMigrationFailed(String)
        case workingDirectoryReconnected(ConversationStore)
        case workingDirectoryReconnectFailed(String)
        case managedMigrationCompleted(
            store: ConversationStore,
            migratedCount: Int
        )
        case managedMigrationFailed(String)
        case managedResetCompleted(store: ConversationStore)
        case managedResetFailed(String)
        case artifactRequested(ArtifactRequest)
        case artifactFolderPickerRequested
        case artifactPermissionDeclined
        case artifactFolderSelected(URL)
        case artifactFolderPickerCancelled
        case artifactFolderPickerFailed(String)
        case artifactConversationEnded(sessionIdentifier: String)
        case artifactWriteCompleted(ArtifactSave, ArtifactResult)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case restore
        case migrateToWorkingDirectory(URL)
        case reconnectWorkingDirectory(URL)
        case migrateToManaged
        case resetManaged
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?

        public init(state: State, effect: Effect? = nil) {
            self.state = state
            self.effect = effect
        }
    }

    public nonisolated struct Actors: Sendable {
        public var loadLocation: @Sendable () -> StorageLocation
        public var saveLocation: @Sendable (StorageLocation) -> Void
        public var loadWorkingDirectory: @Sendable () -> URL?
        public var saveWorkingDirectory: @Sendable (URL) throws -> Void
        public var clearWorkingDirectory: @Sendable () -> Void
        public var createManagedStore: @Sendable () -> ConversationStore
        public var createDirectoryStore: @Sendable (
            _ root: URL
        ) -> ConversationStore
        public var requestPermission: @Sendable (URL) async throws -> Bool

        public init(
            environment: ConversationStorageMachineEnvironment,
            createManagedStore: @escaping @Sendable () -> ConversationStore,
            createDirectoryStore: @escaping @Sendable (
                _ root: URL
            ) -> ConversationStore,
            requestPermission: @escaping @Sendable (
                URL
            ) async throws -> Bool
        ) {
            loadLocation = environment.loadLocation
            saveLocation = environment.saveLocation
            loadWorkingDirectory = environment.loadWorkingDirectory
            saveWorkingDirectory = environment.saveWorkingDirectory
            clearWorkingDirectory = environment.clearWorkingDirectory
            self.createManagedStore = createManagedStore
            self.createDirectoryStore = createDirectoryStore
            self.requestPermission = requestPermission
        }

        public init(
            loadLocation: @escaping @Sendable () -> StorageLocation,
            saveLocation: @escaping @Sendable (StorageLocation) -> Void,
            loadWorkingDirectory: @escaping @Sendable () -> URL?,
            saveWorkingDirectory: @escaping @Sendable (URL) throws -> Void,
            clearWorkingDirectory: @escaping @Sendable () -> Void,
            createManagedStore: @escaping @Sendable () -> ConversationStore,
            createDirectoryStore: @escaping @Sendable (
                _ root: URL
            ) -> ConversationStore,
            requestPermission: @escaping @Sendable (
                URL
            ) async throws -> Bool
        ) {
            self.loadLocation = loadLocation
            self.saveLocation = saveLocation
            self.loadWorkingDirectory = loadWorkingDirectory
            self.saveWorkingDirectory = saveWorkingDirectory
            self.clearWorkingDirectory = clearWorkingDirectory
            self.createManagedStore = createManagedStore
            self.createDirectoryStore = createDirectoryStore
            self.requestPermission = requestPermission
        }
    }

    public private(set) var snapshot: Snapshot
    private let actors: Actors
    private var effectTask: Task<Void, Never>?
    private var artifactTask: Task<Void, Never>?

    public init(
        actors: Actors,
        initialState: State = .restoring
    ) {
        self.actors = actors
        snapshot = Snapshot(
            state: initialState,
            location: .managed,
            activeStore: nil,
            errorMessage: nil,
            pendingWorkingDirectory: nil,
            artifactState: .idle
        )
    }

    public func send(_ event: Event) {
        emit(event)
    }

    public func sendAndSettle(_ event: Event) async {
        emit(event)
        while let task = effectTask ?? artifactTask {
            await task.value
        }
    }

    public func persist(_ conversation: SavedConversation) async throws {
        while let task = effectTask {
            try Task.checkCancellation()
            await task.value
        }
        guard let store = snapshot.activeStore else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try await store.save(conversation)
    }

    private func emit(_ event: Event) {
        let transition = Self.transition(from: snapshot, on: event)
        let storageChanged = snapshot.state != transition.state || transition.location != snapshot.location
        snapshot = Snapshot(
            state: transition.state,
            location: transition.location,
            activeStore: transition.activeStore,
            errorMessage: transition.errorMessage,
            pendingWorkingDirectory:
                transition.pendingWorkingDirectory,
            artifactState: transition.artifactState
        )
        if let effect = transition.effect, effect != .restore || effectTask == nil {
            effectTask = Task {
                await run(effect)
            }
        } else if storageChanged {
            effectTask = nil
        }
        switch transition.artifactEffect {
        case let .write(save, store):
            artifactTask = Task {
                let result: ArtifactResult
                do {
                    result = .saved(try await store.saveArtifact(
                        filename: save.filename, content: save.content, conversation: save.request.conversation,
                        operation: save.request.call.name == Self.updateArtifactToolName ? .update : .create
                    ))
                } catch DirectoryConversationStore.ArtifactError.permissionRequired {
                    result = .permissionRequired
                } catch let error as CocoaError where error.code == .fileReadNoPermission || error.code == .fileWriteNoPermission {
                    result = .permissionRequired
                } catch {
                    result = .error(error.localizedDescription)
                }
                guard !Task.isCancelled else { return }
                artifactTask = nil
                emit(.artifactWriteCompleted(save, result))
            }
        case let .respond(request, result):
            let payload: [String: String] = switch result {
            case let .saved(path): [
                "status": request.call.name == Self.updateArtifactToolName ? "updated" : "saved", "path": path
            ]
            case .cancelled: ["status": "cancelled"]
            case let .error(message): ["status": "error", "error": message]
            case .permissionRequired: ["status": "error", "error": "Working folder access was lost."]
            }
            request.respond(.init(
                name: request.call.name, callId: request.call.callId, contentId: request.call.contentId,
                responseJSON: LiveConversationMachine.ToolCall.serializeArguments(payload)
            ))
        case .cancelWrite:
            artifactTask?.cancel()
            artifactTask = nil
        case nil:
            break
        }
    }

    public static func transition(
        from snapshot: Snapshot,
        on incomingEvent: Event
    ) -> (
        state: State,
        location: StorageLocation,
        activeStore: ConversationStore?,
        errorMessage: String?,
        pendingWorkingDirectory: URL?,
        effect: Effect?,
        artifactState: ArtifactState,
        artifactEffect: ArtifactEffect?
    ) {
        var state = snapshot.state
        var location = snapshot.location
        var activeStore = snapshot.activeStore
        var errorMessage = snapshot.errorMessage
        var pendingWorkingDirectory = snapshot.pendingWorkingDirectory
        var effect: Effect?
        var artifactState = snapshot.artifactState
        var artifactEffect: ArtifactEffect?
        let event: Event
        switch (artifactState, incomingEvent) {
        case let (.pickingFolder, .artifactFolderSelected(url)) where state == .choosingArtifactWorkingDirectory:
            event = .workingDirectorySelected(url)
        case (.pickingFolder, .artifactFolderPickerCancelled) where state == .choosingArtifactWorkingDirectory:
            event = .workingDirectoryPickerCancelled
        case let (.pickingFolder, .artifactFolderPickerFailed(message)) where state == .choosingArtifactWorkingDirectory:
            event = .workingDirectoryPickerFailed(message)
        case (.pickingFolder, .workingDirectorySelected),
             (.pickingFolder, .workingDirectoryPickerCancelled),
             (.pickingFolder, .workingDirectoryPickerFailed):
            return (state, location, activeStore, errorMessage, pendingWorkingDirectory, nil, artifactState, nil)
        default:
            event = incomingEvent
        }

        switch (state, event) {
        case (.restoring, .appeared):
            state = .restoring
            effect = .restore
        case let (.restoring, .restoreCompleted(newLocation, store)):
            location = newLocation
            activeStore = store
            switch newLocation {
            case .managed:
                state = .managed
                errorMessage = nil
            case let .workingDirectory(name):
                state = store == nil
                    ? .permissionRequired(name: name)
                    : .workingDirectory(name: name)
                errorMessage = store == nil
                    ? "Reconnect the working folder to continue."
                    : nil
            }
        case (.managed, .workingDirectorySelectionRequested),
             (.permissionRequired, .workingDirectoryPermissionRequested):
            if artifactState.pending == nil {
                state = .choosingWorkingDirectory
                errorMessage = nil
            }
        case (_, .artifactFolderPickerRequested):
            if case let .awaitingPermission(save, _) = artifactState {
                artifactState = .pickingFolder(save)
                state = .choosingArtifactWorkingDirectory
                errorMessage = nil
            }
        case let (.choosingWorkingDirectory, .workingDirectorySelected(url)),
             let (.choosingArtifactWorkingDirectory, .workingDirectorySelected(url)):
            pendingWorkingDirectory = url
            switch location {
            case .managed:
                state = .migratingToWorkingDirectory
                effect = .migrateToWorkingDirectory(url)
            case let .workingDirectory(name):
                state = .reconnectingWorkingDirectory(name: name)
                effect = .reconnectWorkingDirectory(url)
            }
        case (.choosingWorkingDirectory, .workingDirectoryPickerCancelled),
             (.choosingArtifactWorkingDirectory, .workingDirectoryPickerCancelled):
            state = location == .managed
                ? .managed
                : .permissionRequired(name: location.workingDirectoryName)
        case let (.choosingWorkingDirectory, .workingDirectoryPickerFailed(message)),
             let (.choosingArtifactWorkingDirectory, .workingDirectoryPickerFailed(message)):
            state = location == .managed
                ? .managed
                : .permissionRequired(name: location.workingDirectoryName)
            errorMessage = message
        case let (
            .migratingToWorkingDirectory,
            .workingDirectoryMigrationCompleted(name, store, _)
        ):
            state = .workingDirectory(name: name)
            location = .workingDirectory(name: name)
            activeStore = store
            pendingWorkingDirectory = nil
            errorMessage = nil
        case let (.migratingToWorkingDirectory, .workingDirectoryMigrationFailed(message)):
            state = .managed
            location = .managed
            pendingWorkingDirectory = nil
            errorMessage = message
        case let (.reconnectingWorkingDirectory(name), .workingDirectoryReconnected(store)):
            state = .workingDirectory(name: name)
            activeStore = store
            pendingWorkingDirectory = nil
            errorMessage = nil
        case let (.reconnectingWorkingDirectory(name), .workingDirectoryReconnectFailed(message)):
            state = .permissionRequired(name: name)
            activeStore = nil
            pendingWorkingDirectory = nil
            errorMessage = message
        case (.workingDirectory, .useManagedRequested) where artifactState.pending == nil:
            state = .migratingToManaged
            effect = .migrateToManaged
        case let (.migratingToManaged, .managedMigrationCompleted(store, _)):
            state = .managed
            location = .managed
            activeStore = store
            errorMessage = nil
        case let (.migratingToManaged, .managedMigrationFailed(message)):
            state = .workingDirectory(
                name: location.workingDirectoryName
            )
            errorMessage = message
        case let (.permissionRequired(name), .useManagedRequested) where artifactState.pending == nil:
            state = .confirmingManagedReset(name: name)
        case (.confirmingManagedReset, .managedResetConfirmed):
            state = .resettingManaged
            effect = .resetManaged
        case let (.confirmingManagedReset(name), .managedResetCancelled):
            state = .permissionRequired(name: name)
        case let (.resettingManaged, .managedResetCompleted(store)):
            state = .managed
            location = .managed
            activeStore = store
            errorMessage = nil
        case let (.resettingManaged, .managedResetFailed(message)):
            state = .permissionRequired(
                name: location.workingDirectoryName
            )
            errorMessage = message
        default:
            break
        }

        switch (artifactState, event) {
        case let (.idle, .artifactRequested(request)):
            let arguments = request.call.arguments
            if [artifactToolName, updateArtifactToolName].contains(request.call.name),
               let filename = arguments["filename"] as? String,
               let content = arguments["content"] as? String,
               DirectoryConversationStore.isArtifactFilename(filename) {
                artifactState = .waitingForStorage(.init(request: request, filename: filename, content: content))
                if case .restoring = state { effect = .restore }
            } else {
                artifactEffect = .respond(request, .error("Provide a valid filename (not a path) and text content."))
            }
        case let (_, .artifactRequested(request)):
            artifactEffect = .respond(request, .error("Another artifact write is pending."))
        case let (.awaitingPermission(save, _), .artifactPermissionDeclined),
             let (.pickingFolder(save), .workingDirectoryPickerCancelled):
            artifactState = .idle
            artifactEffect = .respond(save.request, .cancelled)
        case let (.pickingFolder(save), .workingDirectoryPickerFailed(message)),
             let (.pickingFolder(save), .workingDirectoryMigrationFailed(message)),
             let (.pickingFolder(save), .workingDirectoryReconnectFailed(message)):
            artifactState = .idle
            artifactEffect = .respond(save.request, .error(message))
        case let (.pickingFolder(save), .workingDirectoryMigrationCompleted),
             let (.pickingFolder(save), .workingDirectoryReconnected):
            artifactState = .waitingForStorage(save)
        case let (.saving(save), .artifactWriteCompleted(completed, result))
            where save.request.sessionIdentifier == completed.request.sessionIdentifier &&
                  save.request.call == completed.request.call:
            if case .permissionRequired = result, case let .workingDirectory(name) = location {
                state = .permissionRequired(name: name)
                activeStore = nil
                artifactState = .awaitingPermission(save, .reconnect(filename: save.filename, folderName: name))
            } else {
                artifactState = .idle
                artifactEffect = .respond(save.request, result)
            }
        case let (_, .artifactConversationEnded(sessionIdentifier))
            where artifactState.pending?.request.sessionIdentifier == sessionIdentifier:
            if case .pickingFolder = artifactState, case .choosingArtifactWorkingDirectory = state {
                state = location == .managed ? .managed : .permissionRequired(name: location.workingDirectoryName)
            }
            artifactState = .idle
            artifactEffect = .cancelWrite
        default:
            break
        }

        if case let .waitingForStorage(save) = artifactState {
            switch state {
            case .managed:
                if save.request.call.name == updateArtifactToolName {
                    artifactState = .idle
                    artifactEffect = .respond(save.request, .error("No working folder is configured for this artifact."))
                } else {
                    artifactState = .awaitingPermission(save, .choose(filename: save.filename))
                }
            case let .permissionRequired(name):
                artifactState = .awaitingPermission(save, .reconnect(filename: save.filename, folderName: name))
            case .workingDirectory:
                if let store = activeStore as? DirectoryConversationStore {
                    artifactState = .saving(save)
                    artifactEffect = .write(save, store)
                } else {
                    artifactState = .idle
                    artifactEffect = .respond(save.request, .error("The working folder is not available."))
                }
            default:
                break
            }
        }

        return (
            state,
            location,
            activeStore,
            errorMessage,
            pendingWorkingDirectory,
            effect,
            artifactState,
            artifactEffect
        )
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case .restore:
            let location = actors.loadLocation()
            switch location {
            case .managed:
                emit(
                    .restoreCompleted(
                        location: .managed,
                        store: actors.createManagedStore()
                    )
                )
            case .workingDirectory:
                guard let url = actors.loadWorkingDirectory() else {
                    emit(
                        .restoreCompleted(
                            location: location,
                            store: nil
                        )
                    )
                    return
                }
                do {
                    let accessible =
                        try await actors.requestPermission(url)
                    emit(
                        .restoreCompleted(
                            location: location,
                            store: accessible
                                ? actors.createDirectoryStore(url)
                                : nil
                        )
                    )
                } catch {
                    emit(
                        .restoreCompleted(
                            location: location,
                            store: nil
                        )
                    )
                }
            }
        case let .migrateToWorkingDirectory(url):
            let source = snapshot.activeStore ?? actors.createManagedStore()
            let target = actors.createDirectoryStore(url)
            do {
                let sourceRecords = try await source.exportAll()
                let targetRecords = try await target.exportAll()
                var merged: [String: SavedConversation] = [:]
                for record in targetRecords {
                    merged["\(record.userID):\(record.id)"] = record
                }
                for record in sourceRecords {
                    let key = "\(record.userID):\(record.id)"
                    if let existing = merged[key],
                       existing.updatedAt > record.updatedAt {
                        continue
                    }
                    merged[key] = record
                }
                let records = Array(merged.values)
                try await target.replaceAll(records)
                guard try await target.exportAll().count == records.count else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try actors.saveWorkingDirectory(url)
                actors.saveLocation(
                    .workingDirectory(name: url.lastPathComponent)
                )
                try? await source.replaceAll([])
                emit(
                    .workingDirectoryMigrationCompleted(
                        name: url.lastPathComponent,
                        store: target,
                        migratedCount: sourceRecords.count
                    )
                )
            } catch {
                emit(
                    .workingDirectoryMigrationFailed(
                        error.localizedDescription
                    )
                )
            }
        case let .reconnectWorkingDirectory(url):
            do {
                guard url.lastPathComponent == snapshot.location.workingDirectoryName,
                      actors.loadWorkingDirectory().map({
                          $0.standardizedFileURL == url.standardizedFileURL
                      }) != false else {
                    emit(.workingDirectoryReconnectFailed("Select the original working folder."))
                    return
                }
                guard try await actors.requestPermission(url) else {
                    throw CocoaError(.fileReadNoPermission)
                }
                let store = actors.createDirectoryStore(url)
                _ = try await store.exportAll()
                try actors.saveWorkingDirectory(url)
                emit(.workingDirectoryReconnected(store))
            } catch {
                emit(.workingDirectoryReconnectFailed(error.localizedDescription))
            }
        case .migrateToManaged:
            guard let source = snapshot.activeStore else {
                emit(
                    .managedMigrationFailed(
                        "The working folder is not available."
                    )
                )
                return
            }
            let managed = actors.createManagedStore()
            do {
                let sourceRecords = try await source.exportAll()
                let managedRecords = try await managed.exportAll()
                var merged: [String: SavedConversation] = [:]
                for record in managedRecords {
                    merged["\(record.userID):\(record.id)"] = record
                }
                for record in sourceRecords {
                    let key = "\(record.userID):\(record.id)"
                    if let existing = merged[key],
                       existing.updatedAt > record.updatedAt {
                        continue
                    }
                    merged[key] = record
                }
                let records = Array(merged.values)
                try await managed.replaceAll(records)
                guard try await managed.exportAll().count == records.count else {
                    throw CocoaError(.fileWriteUnknown)
                }
                actors.saveLocation(.managed)
                actors.clearWorkingDirectory()
                emit(
                    .managedMigrationCompleted(
                        store: managed,
                        migratedCount: sourceRecords.count
                    )
                )
            } catch {
                emit(
                    .managedMigrationFailed(error.localizedDescription)
                )
            }
        case .resetManaged:
            actors.saveLocation(.managed)
            actors.clearWorkingDirectory()
            emit(
                .managedResetCompleted(
                    store: actors.createManagedStore()
                )
            )
        }
    }
}

private extension ConversationStorageMachine.StorageLocation {
    var workingDirectoryName: String {
        if case let .workingDirectory(name) = self {
            return name
        }
        return ""
    }
}

public struct PlatformConversationStorageEnvironment: ConversationStorageMachineEnvironment {
    private static let locationKey = "agent-please.storage-location"
    private static let bookmarkKey = "agent-please.working-directory-bookmark"

    public init() {}

    public var loadLocation: @Sendable () -> ConversationStorageMachine.StorageLocation {
        {
            guard let name = UserDefaults.standard.string(
                forKey: Self.locationKey
            ) else {
                return .managed
            }
            return .workingDirectory(name: name)
        }
    }

    public var saveLocation: @Sendable (ConversationStorageMachine.StorageLocation) -> Void {
        { location in
            switch location {
            case .managed:
                UserDefaults.standard.removeObject(
                    forKey: Self.locationKey
                )
            case let .workingDirectory(name):
                UserDefaults.standard.set(
                    name,
                    forKey: Self.locationKey
                )
            }
        }
    }

    public var loadWorkingDirectory: @Sendable () -> URL? {
        {
            guard let data = UserDefaults.standard.data(
                forKey: Self.bookmarkKey
            ) else {
                return nil
            }
            var stale = false
            return try? URL(
                resolvingBookmarkData: data,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        }
    }

    public var saveWorkingDirectory: @Sendable (URL) throws -> Void {
        { url in
            guard url.startAccessingSecurityScopedResource() else {
                throw CocoaError(.fileReadNoPermission)
            }
            defer { url.stopAccessingSecurityScopedResource() }
            let bookmark = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        }
    }

    public var clearWorkingDirectory: @Sendable () -> Void {
        {
            UserDefaults.standard.removeObject(
                forKey: Self.bookmarkKey
            )
        }
    }
}

public protocol ConversationStorageMachineEnvironment: Sendable {
    var loadLocation: @Sendable () -> ConversationStorageMachine.StorageLocation { get }
    var saveLocation: @Sendable (ConversationStorageMachine.StorageLocation) -> Void { get }
    var loadWorkingDirectory: @Sendable () -> URL? { get }
    var saveWorkingDirectory: @Sendable (URL) throws -> Void { get }
    var clearWorkingDirectory: @Sendable () -> Void { get }
}
