import AppKit
import Foundation
import UniformTypeIdentifiers

public actor StorageMachine {
    public nonisolated struct MigrationOutcome: Equatable, Sendable {
        public let location: StorageLocation
        public let count: Int

        public init(location: StorageLocation, count: Int) {
            self.location = location
            self.count = count
        }
    }

    public nonisolated enum State: Equatable, Sendable {
        case loading
        case managed(message: String?)
        case choosingFolder(current: StorageLocation)
        case migrating(target: StorageLocation)
        case workingDirectory(path: URL, message: String?)
        case confirmingManaged(path: URL)
        case failed(location: StorageLocation, message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case appeared
        case locationLoaded(Result<StorageLocation, DesktopFeatureError>)
        case chooseFolderRequested
        case folderPicked(URL?)
        case migrationCompleted(Result<MigrationOutcome, DesktopFeatureError>)
        case useManagedRequested
        case managedConfirmed(importExisting: Bool)
        case managedCancelled
        case dismissed
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case loadLocation
        case pickFolder
        case migrateToFolder(URL)
        case switchToManaged(importExisting: Bool)
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effects: [Effect]

        public init(state: State, effects: [Effect] = []) {
            self.state = state
            self.effects = effects
        }
    }

    public nonisolated struct Actors: Sendable {
        public var loadLocation: @Sendable () async throws -> StorageLocation
        public var pickFolder: @Sendable () async -> URL?
        public var migrateToFolder: @Sendable (URL) async throws -> Int
        public var switchToManaged: @Sendable (Bool) async throws -> Int

        public init(
            loadLocation: @escaping @Sendable () async throws -> StorageLocation,
            pickFolder: @escaping @Sendable () async -> URL?,
            migrateToFolder: @escaping @Sendable (URL) async throws -> Int,
            switchToManaged: @escaping @Sendable (Bool) async throws -> Int
        ) {
            self.loadLocation = loadLocation
            self.pickFolder = pickFolder
            self.migrateToFolder = migrateToFolder
            self.switchToManaged = switchToManaged
        }
    }

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State

    public init(state: State = .loading, actors: Actors) {
        var capturedContinuation: AsyncStream<State>.Continuation?
        states = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
        self.state = state
        self.actors = actors
    }

    public nonisolated static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.loading, .appeared):
            return Transition(state: .loading, effects: [.loadLocation])
        case let (.loading, .locationLoaded(.success(location))):
            return switch location {
            case .managed:
                Transition(state: .managed(message: nil))
            case let .workingDirectory(path):
                Transition(state: .workingDirectory(path: path, message: nil))
            }
        case let (.loading, .locationLoaded(.failure(error))):
            return Transition(
                state: .failed(location: .managed, message: error.message)
            )
        case (.managed, .chooseFolderRequested),
            (.workingDirectory, .chooseFolderRequested):
            let current: StorageLocation = switch state {
            case .managed:
                .managed
            case let .workingDirectory(path, _):
                .workingDirectory(path)
            default:
                .managed
            }
            return Transition(
                state: .choosingFolder(current: current),
                effects: [.pickFolder]
            )
        case let (.choosingFolder, .folderPicked(path?)):
            return Transition(
                state: .migrating(target: .workingDirectory(path)),
                effects: [.migrateToFolder(path)]
            )
        case let (.choosingFolder(current), .folderPicked(nil)):
            return switch current {
            case .managed:
                Transition(state: .managed(message: nil))
            case let .workingDirectory(path):
                Transition(state: .workingDirectory(path: path, message: nil))
            }
        case let (.migrating, .migrationCompleted(.success(outcome))):
            return switch outcome.location {
            case .managed:
                Transition(
                    state: .managed(
                        message: "Moved \(outcome.count) conversation\(outcome.count == 1 ? "" : "s") to this location."
                    )
                )
            case let .workingDirectory(path):
                Transition(
                    state: .workingDirectory(
                        path: path,
                        message: "Moved \(outcome.count) conversation\(outcome.count == 1 ? "" : "s") to this location."
                    )
                )
            }
        case let (.migrating(target), .migrationCompleted(.failure(error))):
            return Transition(state: .failed(location: target, message: error.message))
        case let (.workingDirectory(path, _), .useManagedRequested):
            return Transition(state: .confirmingManaged(path: path))
        case let (.confirmingManaged(path), .managedCancelled):
            return Transition(state: .workingDirectory(path: path, message: nil))
        case let (.confirmingManaged, .managedConfirmed(importExisting)):
            return Transition(
                state: .migrating(target: .managed),
                effects: [.switchToManaged(importExisting: importExisting)]
            )
        case let (.failed(location, _), .dismissed),
            let (.failed(location, _), .appeared):
            return switch location {
            case .managed:
                Transition(state: .managed(message: nil))
            case let .workingDirectory(path):
                Transition(state: .workingDirectory(path: path, message: nil))
            }
        default:
            return Transition(state: state)
        }
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        continuation.yield(state)
        for effect in transition.effects {
            Task { [weak self] in
                await self?.run(effect)
            }
        }
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case .loadLocation:
            do {
                send(.locationLoaded(.success(try await actors.loadLocation())))
            } catch {
                send(
                    .locationLoaded(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case .pickFolder:
            send(.folderPicked(await actors.pickFolder()))
        case let .migrateToFolder(path):
            do {
                let count = try await actors.migrateToFolder(path)
                send(
                    .migrationCompleted(
                        .success(
                            MigrationOutcome(
                                location: .workingDirectory(path),
                                count: count
                            )
                        )
                    )
                )
            } catch {
                send(
                    .migrationCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .switchToManaged(importExisting):
            do {
                let count = try await actors.switchToManaged(importExisting)
                send(
                    .migrationCompleted(
                        .success(
                            MigrationOutcome(location: .managed, count: count)
                        )
                    )
                )
            } catch {
                send(
                    .migrationCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        }
    }
}

extension StorageMachine.Actors {
    public static func live(storage: ConversationStorage) -> StorageMachine.Actors {
        StorageMachine.Actors(
            loadLocation: { await storage.location },
            pickFolder: {
                await MainActor.run {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Choose"
                    panel.message = "Choose where Agent Please stores conversations and files."
                    return panel.runModal() == .OK ? panel.url : nil
                }
            },
            migrateToFolder: { path in
                try await storage.switchTo(
                    .workingDirectory(path),
                    importExisting: true
                ).1
            },
            switchToManaged: { importExisting in
                try await storage.switchTo(
                    .managed,
                    importExisting: importExisting
                ).1
            }
        )
    }
}