import AppKit
import Foundation
import UniformTypeIdentifiers

public actor HandoffMachine {
    public nonisolated enum State: Equatable, Sendable {
        case idle
        case exporting
        case exported(json: String)
        case saving
        case saved(path: String)
        case importing
        case imported(count: Int)
        case failed(message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case exportRequested
        case exportCompleted(Result<String, DesktopFeatureError>)
        case saveRequested
        case saveCompleted(Result<String?, DesktopFeatureError>)
        case importRequested
        case importCompleted(Result<Int?, DesktopFeatureError>)
        case dismissed
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case export
        case saveFile(String)
        case pickAndImport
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
        public var export: @Sendable () async throws -> String
        public var saveFile: @Sendable (String) async throws -> String?
        public var pickAndImport: @Sendable () async throws -> Int?

        public init(
            export: @escaping @Sendable () async throws -> String,
            saveFile: @escaping @Sendable (String) async throws -> String?,
            pickAndImport: @escaping @Sendable () async throws -> Int?
        ) {
            self.export = export
            self.saveFile = saveFile
            self.pickAndImport = pickAndImport
        }
    }

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State

    public init(state: State = .idle, actors: Actors) {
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
        case (.idle, .exportRequested):
            Transition(state: .exporting, effects: [.export])
        case let (.exporting, .exportCompleted(.success(json))):
            Transition(state: .exported(json: json))
        case let (.exporting, .exportCompleted(.failure(error))):
            Transition(state: .failed(message: error.message))
        case let (.exported(json), .saveRequested):
            Transition(state: .saving, effects: [.saveFile(json)])
        case let (.saving, .saveCompleted(.success(path?))):
            Transition(state: .saved(path: path))
        case (.saving, .saveCompleted(.success(nil))):
            Transition(state: .idle)
        case let (.saving, .saveCompleted(.failure(error))):
            Transition(state: .failed(message: error.message))
        case (.idle, .importRequested):
            Transition(state: .importing, effects: [.pickAndImport])
        case let (.importing, .importCompleted(.success(count?))):
            Transition(state: .imported(count: count))
        case (.importing, .importCompleted(.success(nil))):
            Transition(state: .idle)
        case let (.importing, .importCompleted(.failure(error))):
            Transition(state: .failed(message: error.message))
        case (.exported, .dismissed),
            (.saved, .dismissed),
            (.imported, .dismissed),
            (.failed, .dismissed):
            Transition(state: .idle)
        default:
            Transition(state: state)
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
        case .export:
            do {
                send(.exportCompleted(.success(try await actors.export())))
            } catch {
                send(
                    .exportCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .saveFile(json):
            do {
                send(
                    .saveCompleted(
                        .success(try await actors.saveFile(json))
                    )
                )
            } catch {
                send(
                    .saveCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case .pickAndImport:
            do {
                send(
                    .importCompleted(
                        .success(try await actors.pickAndImport())
                    )
                )
            } catch {
                send(
                    .importCompleted(
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        }
    }
}

extension HandoffMachine.Actors {
    public static func live(storage: ConversationStorage) -> HandoffMachine.Actors {
        HandoffMachine.Actors(
            export: {
                try await storage.exportHandoff(source: "macos")
            },
            saveFile: { json in
                let url = await MainActor.run {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.json]
                    panel.nameFieldStringValue = "agent-please-conversations.json"
                    panel.message = "Choose where to save the handoff file."
                    return panel.runModal() == .OK ? panel.url : nil
                }
                guard let url else {
                    return nil
                }
                try Data(json.utf8).write(to: url, options: .atomic)
                return url.path
            },
            pickAndImport: {
                let url = await MainActor.run {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.allowedContentTypes = [.json]
                    panel.prompt = "Import"
                    panel.message = "Choose an Agent Please handoff file."
                    return panel.runModal() == .OK ? panel.url : nil
                }
                guard let url else {
                    return nil
                }
                let json = try String(contentsOf: url, encoding: .utf8)
                return try await storage.importHandoff(json)
            }
        )
    }
}