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
    }
}

public actor ConversationStorageMachine {
    public nonisolated struct Snapshot: Equatable, Sendable {
        public let state: State
        public let location: StorageLocation
        public let activeStore: ConversationStore?
        public let errorMessage: String?
        public let pendingWorkingDirectory: URL?

        public static func == (
            lhs: Snapshot,
            rhs: Snapshot
        ) -> Bool {
            lhs.state == rhs.state &&
                lhs.location == rhs.location &&
                lhs.errorMessage == rhs.errorMessage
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
    private var effectGeneration = 0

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
            pendingWorkingDirectory: nil
        )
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
            state: transition.state,
            location: transition.location,
            activeStore: transition.activeStore,
            errorMessage: transition.errorMessage,
            pendingWorkingDirectory:
                transition.pendingWorkingDirectory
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
        state: State,
        location: StorageLocation,
        activeStore: ConversationStore?,
        errorMessage: String?,
        pendingWorkingDirectory: URL?,
        effect: Effect?
    ) {
        var state = snapshot.state
        var location = snapshot.location
        var activeStore = snapshot.activeStore
        var errorMessage = snapshot.errorMessage
        var pendingWorkingDirectory = snapshot.pendingWorkingDirectory
        var effect: Effect?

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
            state = .choosingWorkingDirectory
            errorMessage = nil
        case let (.choosingWorkingDirectory, .workingDirectorySelected(url)):
            pendingWorkingDirectory = url
            switch location {
            case .managed:
                state = .migratingToWorkingDirectory
                effect = .migrateToWorkingDirectory(url)
            case let .workingDirectory(name):
                state = .reconnectingWorkingDirectory(name: name)
                effect = .reconnectWorkingDirectory(url)
            }
        case (.choosingWorkingDirectory, .workingDirectoryPickerCancelled):
            state = location == .managed
                ? .managed
                : .permissionRequired(name: location.workingDirectoryName)
        case let (.choosingWorkingDirectory, .workingDirectoryPickerFailed(message)):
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
        case (.workingDirectory, .useManagedRequested):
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
        case let (.permissionRequired(name), .useManagedRequested):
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

        return (
            state,
            location,
            activeStore,
            errorMessage,
            pendingWorkingDirectory,
            effect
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
            let source = actors.createManagedStore()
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
