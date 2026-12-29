import Foundation
import Observation
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
@Observable
public final class AppUpdateMachine {
    public nonisolated enum State: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case available(latestVersion: Int)
        case dismissed
        case failed(message: String)
    }

    public nonisolated enum Event: Sendable {
        case appeared
        case foregrounded
        case checkSucceeded(latestVersion: Int, currentVersion: Int)
        case checkFailed(String)
        case updateRequested
        case dismissed
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case checkForUpdate
        case openAppStore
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
        public var checkForUpdate: @MainActor () async throws -> Int
        public var openAppStore: @MainActor () -> Void

        public init(
            checkForUpdate: @escaping @MainActor () async throws -> Int,
            openAppStore: @escaping @MainActor () -> Void
        ) {
            self.checkForUpdate = checkForUpdate
            self.openAppStore = openAppStore
        }
    }

    public private(set) var state: State

    private let currentVersion: Int
    private let actors: Actors
    private var task: Task<Void, Never>?
    private let logger = Logger(subsystem: "ai.agentplease", category: "AppUpdate")

    public init(
        currentVersion: Int,
        state: State = .idle,
        actors: Actors
    ) {
        self.currentVersion = currentVersion
        self.state = state
        self.actors = actors
    }

    public static var installedVersion: Int {
        let version = Bundle.main.infoDictionary?[
            "CFBundleShortVersionString"
        ] as? String
        return Int(version ?? "") ?? 0
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        if let effect = transition.effect {
            run(effect)
        }
    }

    public static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case (.idle, .appeared), (.idle, .foregrounded),
             (.upToDate, .foregrounded), (.failed, .foregrounded):
            Transition(state: .checking, effect: .checkForUpdate)
        case let (.checking, .checkSucceeded(latestVersion, currentVersion)):
            Transition(
                state: latestVersion > currentVersion
                    ? .available(latestVersion: latestVersion)
                    : .upToDate
            )
        case (.checking, let .checkFailed(message)):
            Transition(state: .failed(message: message))
        case (.available, .updateRequested):
            Transition(state: .dismissed, effect: .openAppStore)
        case (.available, .dismissed):
            Transition(state: .dismissed)
        case (.failed, .dismissed):
            Transition(state: .dismissed)
        default:
            Transition(state: state)
        }
    }

    private func run(_ effect: Effect) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            switch effect {
            case .checkForUpdate:
                do {
                    let latestVersion = try await actors.checkForUpdate()
                    logger.notice("App Store lookup: installed version \(self.currentVersion, privacy: .public), store version \(latestVersion, privacy: .public)")
                    send(.checkSucceeded(
                        latestVersion: latestVersion,
                        currentVersion: currentVersion
                    ))
                    if case .available = state {
                        logger.notice("Requesting the update alert")
                    }
                } catch is CancellationError {
                    return
                } catch {
                    logger.error("App Store lookup failed: \(error.localizedDescription, privacy: .public)")
                    send(.checkFailed(error.localizedDescription))
                }
            case .openAppStore:
                actors.openAppStore()
            }
        }
    }
}

extension AppUpdateMachine.Actors {
    @MainActor
    public static func live(
        appStoreIdentifier: String = "6846977567"
    ) -> AppUpdateMachine.Actors {
        AppUpdateMachine.Actors(
            checkForUpdate: {
                #if DEBUG
                if let forcedVersion = ProcessInfo.processInfo.environment[
                    "AGENT_PLEASE_FORCE_UPDATE_VERSION"
                ].flatMap({ Int($0) }) {
                    return forcedVersion
                }
                #endif
                var components = URLComponents(
                    string: "https://itunes.apple.com/lookup"
                )
                components?.queryItems = [
                    URLQueryItem(name: "id", value: appStoreIdentifier),
                    URLQueryItem(name: "country", value: "us")
                ]
                guard let url = components?.url else {
                    throw URLError(.badURL)
                }
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) =
                    try await URLSession.shared.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse,
                      (200..<300).contains(httpResponse.statusCode)
                else {
                    throw URLError(.badServerResponse)
                }
                let payload = try JSONSerialization.jsonObject(
                    with: data
                ) as? [String: Any]
                let results = payload?["results"] as? [[String: Any]]
                guard let versionString = results?.first?["version"] as? String,
                      let version = versionString
                        .split(separator: ".")
                        .first
                        .flatMap({ Int($0) })
                else {
                    throw URLError(.cannotParseResponse)
                }
                return version
            },
            openAppStore: {
                guard let url = URL(
                    string: "itms-apps://itunes.apple.com/app/id\(appStoreIdentifier)"
                ) else {
                    return
                }
                #if canImport(UIKit)
                UIApplication.shared.open(url)
                #elseif canImport(AppKit)
                NSWorkspace.shared.open(url)
                #endif
            }
        )
    }
}