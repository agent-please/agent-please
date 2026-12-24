import Foundation
import Observation

@MainActor
@Observable
public final class ConversationHandoffController {
    public private(set) var state: ConversationHandoffMachine.State = .idle
    public private(set) var exported: ConversationHandoffMachine.Package?
    public private(set) var importedConversationCount = 0
    public private(set) var errorMessage: String?

    private let machine: ConversationHandoffMachine

    public init(storageController: ConversationStorageController) {
        machine = ConversationHandoffMachine(
            storageController: storageController
        )
    }

    public func send(_ event: ConversationHandoffMachine.Event) {
        Task {
            await machine.sendAndSettle(event)
            await refresh()
        }
    }

    public func sendAndSettle(
        _ event: ConversationHandoffMachine.Event
    ) async {
        await machine.sendAndSettle(event)
        await refresh()
    }

    private func refresh() async {
        let snapshot = await machine.snapshot
        state = snapshot.state
        exported = snapshot.exported
        importedConversationCount = snapshot.importedConversationCount
        errorMessage = snapshot.errorMessage
    }
}

public actor ConversationHandoffMachine {
    public nonisolated struct Package: Codable, Equatable, Sendable {
        public let manifest: Manifest
    }

    public nonisolated struct Manifest: Codable, Equatable, Sendable {
        public let schemaVersion: Int
        public let exportedAt: Date
        public let source: String
        public let conversations: [SavedConversation]
        public let grants: [GrantReference]
    }

    public nonisolated struct GrantReference: Codable, Equatable, Sendable {
        public let shareId: String
        public let displayName: String
        public let requiredForResume: Bool
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case exporting
        case exported
        case importing
        case imported
    }

    public nonisolated enum Event: Sendable {
        case exportRequested
        case importRequested(Data)
        case dismissed
        case exportCompleted(Package)
        case exportFailed(String)
        case importCompleted(Int)
        case importFailed(String)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case exportConversations
        case importConversations(Data)
    }

    public nonisolated struct Snapshot: Equatable, Sendable {
        public let state: State
        public let exported: Package?
        public let importedConversationCount: Int
        public let errorMessage: String?
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?

        public init(state: State, effect: Effect? = nil) {
            self.state = state
            self.effect = effect
        }
    }

    public private(set) var snapshot = Snapshot(
        state: .idle,
        exported: nil,
        importedConversationCount: 0,
        errorMessage: nil
    )
    private let storageController: ConversationStorageController
    private var effectTask: Task<Void, Never>?
    private var effectGeneration = 0

    public init(storageController: ConversationStorageController) {
        self.storageController = storageController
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
        let transition = Self.transition(from: snapshot.state, on: event)
        let importedCount: Int
        switch event {
        case let .importCompleted(count):
            importedCount = count
        default:
            importedCount = snapshot.importedConversationCount
        }
        snapshot = Snapshot(
            state: transition.state,
            exported: transition.state == .exported
                ? snapshot.exported
                : nil,
            importedConversationCount: importedCount,
            errorMessage: nil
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
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.idle, .exportRequested):
            Transition(state: .exporting, effect: .exportConversations)
        case (.idle, .importRequested(let data)),
             (.exported, .importRequested(let data)),
             (.imported, .importRequested(let data)):
            Transition(state: .importing, effect: .importConversations(data))
        case (.exporting, .exportCompleted):
            Transition(state: .exported)
        case (.exporting, .exportFailed):
            Transition(state: .idle)
        case (.importing, .importCompleted):
            Transition(state: .imported)
        case (.importing, .importFailed):
            Transition(state: .idle)
        case (.exported, .dismissed), (.imported, .dismissed):
            Transition(state: .idle)
        default:
            Transition(state: state)
        }
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case .exportConversations:
            guard let store = await storageController.activeStoreSnapshot() else {
                emit(.exportFailed("Reconnect the working folder to export."))
                return
            }
            do {
                let conversations = try await store.exportAll()
                let manifest = Manifest(
                    schemaVersion: 1,
                    exportedAt: Date(),
                    source: "ios",
                    conversations: conversations,
                    grants: []
                )
                let package = Package(manifest: manifest)
                snapshot = Snapshot(
                    state: .exported,
                    exported: package,
                    importedConversationCount: 0,
                    errorMessage: nil
                )
                emit(.exportCompleted(package))
            } catch {
                snapshot = Snapshot(
                    state: .idle,
                    exported: nil,
                    importedConversationCount: 0,
                    errorMessage: error.localizedDescription
                )
                emit(.exportFailed(error.localizedDescription))
            }
        case let .importConversations(data):
            guard let store = await storageController.activeStoreSnapshot() else {
                emit(.importFailed("Reconnect the working folder to import."))
                return
            }
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .millisecondsSince1970
                let package = try decoder.decode(Package.self, from: data)
                guard package.manifest.schemaVersion == 1 else {
                    throw CocoaError(.coderReadCorrupt)
                }
                for conversation in package.manifest.conversations {
                    try await store.save(conversation)
                }
                emit(
                    .importCompleted(
                        package.manifest.conversations.count
                    )
                )
            } catch {
                snapshot = Snapshot(
                    state: .idle,
                    exported: nil,
                    importedConversationCount: 0,
                    errorMessage: error.localizedDescription
                )
                emit(.importFailed(error.localizedDescription))
            }
        }
    }
}
