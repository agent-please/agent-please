import Foundation
import Observation
import SwiftSoup

public nonisolated struct SearchResult: Codable, Equatable, Sendable,
    Identifiable
{
    public let title: String
    public let url: String
    public let snippet: String

    public var id: String { url }

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

public nonisolated enum SearchFailure: Error, Equatable, Sendable {
    case blocked
    case httpStatus(Int)
    case invalidResponse

    public var message: String {
        switch self {
        case .blocked:
            "DuckDuckGo returned its bot check instead of search results."
        case let .httpStatus(statusCode):
            "DuckDuckGo returned HTTP \(statusCode)."
        case .invalidResponse:
            "DuckDuckGo returned an unreadable response."
        }
    }
}

public nonisolated struct SearchTransport: Sendable {
    public let search: @Sendable (String) async throws -> [SearchResult]

    public init(
        search: @escaping @Sendable (String) async throws -> [SearchResult]
    ) {
        self.search = search
    }

    public static func live() -> SearchTransport {
        SearchTransport { query in
            try await duckDuckGoSearch(query)
        }
    }

    private static func duckDuckGoSearch(
        _ query: String
    ) async throws -> [SearchResult] {
        let url = URL(string: "https://html.duckduckgo.com/html/")!
        // * DuckDuckGo returns a 202 bot challenge for GETs and
        // some mobile browser user agents. A POST with mobile Safari's
        // user agent is the device-side request that returns results.
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue(
            "text/html,application/xhtml+xml",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(
            safariUserAgent,
            forHTTPHeaderField: "User-Agent"
        )

        var allowedCharacters = CharacterSet.alphanumerics
        allowedCharacters.insert(charactersIn: "-._~")
        let encodedQuery =
            query.addingPercentEncoding(
                withAllowedCharacters: allowedCharacters
            ) ?? ""
        request.httpBody = Data("q=\(encodedQuery)".utf8)

        let (data, response) = try await URLSession.shared.data(
            for: request
        )
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SearchFailure.invalidResponse
        }
        let html = String(decoding: data, as: UTF8.self)
        if httpResponse.statusCode == 202
            || html.localizedCaseInsensitiveContains(
                "complete the following challenge"
            )
            || html.localizedCaseInsensitiveContains(
                "bots use DuckDuckGo"
            )
        {
            throw SearchFailure.blocked
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw SearchFailure.httpStatus(httpResponse.statusCode)
        }
        return parseDuckDuckGoResults(html: html)
    }

    private static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 "
        + "Mobile/15E148 Safari/604.1"

    public static func parseDuckDuckGoResults(
        html: String,
        limit: Int = 5
    ) -> [SearchResult] {
        guard let document = try? SwiftSoup.parse(html) else {
            return []
        }
        let elements =
            (try? document.select("div.result:not(.result--ad)").array())
            ?? []
        var results: [SearchResult] = []
        for element in elements {
            guard
                let anchor = try? element.select("a.result__a").first(),
                let title = try? anchor.text(),
                let rawURL = try? anchor.attr("href"),
                !title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty,
                !rawURL.isEmpty
            else {
                continue
            }
            let snippet =
                (try? element.select(
                    "a.result__snippet, .result__snippet"
                ).first()?.text()) ?? ""
            results.append(
                SearchResult(
                    title: title.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ),
                    url: normalizeResultURL(rawURL),
                    snippet: snippet.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )
                )
            )
            if results.count == limit {
                break
            }
        }
        return results
    }

    private static func normalizeResultURL(_ rawURL: String) -> String {
        let resolvedURL =
            rawURL.hasPrefix("//") ? "https:\(rawURL)" : rawURL
        guard
            let components = URLComponents(string: resolvedURL),
            components.host?.hasSuffix("duckduckgo.com") == true,
            let redirectTarget = components.queryItems?.first(
                where: { $0.name == "uddg" }
            )?.value,
            !redirectTarget.isEmpty
        else {
            return resolvedURL
        }
        return redirectTarget
    }
}

@MainActor
@Observable
public final class SearchMachine {
    public nonisolated static let toolName = "web_search"
    public nonisolated static let toolDescription =
        "Search the web for current information. Use this when the user asks about recent events, current facts, products, documentation, or anything that may have changed after your training data. Return concise answers grounded in the search results and cite the relevant sources."

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case searching(query: String)
        case showingResults(query: String, results: [SearchResult])
        case failed(message: String)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case requested(LiveConversationMachine.ToolCall)
        case succeeded(
            LiveConversationMachine.ToolCall,
            [SearchResult]
        )
        case failed(LiveConversationMachine.ToolCall, String)
        case dismissed
        case cancelled
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case search(LiveConversationMachine.ToolCall, query: String)
        case respond(LiveConversationMachine.ToolResponse)
    }

    public nonisolated struct Snapshot: Equatable, Sendable {
        public var state: State
        public var pendingCall: LiveConversationMachine.ToolCall?

        public init(
            state: State = .idle,
            pendingCall: LiveConversationMachine.ToolCall? = nil
        ) {
            self.state = state
            self.pendingCall = pendingCall
        }
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let snapshot: Snapshot
        public let effect: Effect?

        public init(snapshot: Snapshot, effect: Effect? = nil) {
            self.snapshot = snapshot
            self.effect = effect
        }
    }

    public private(set) var state: State = .idle
    public var onToolResponse:
        (@MainActor (LiveConversationMachine.ToolResponse) -> Void)?

    private var snapshot = Snapshot()
    private let transport: SearchTransport
    private var searchTask: Task<Void, Never>?

    public init(transport: SearchTransport = .live()) {
        self.transport = transport
    }

    public func send(_ event: Event) {
        if event == .cancelled {
            searchTask?.cancel()
            searchTask = nil
        }
        let transition = Self.transition(snapshot, on: event)
        snapshot = transition.snapshot
        state = snapshot.state
        if let effect = transition.effect {
            run(effect)
        }
    }

    public static func transition(
        _ snapshot: Snapshot,
        on event: Event
    ) -> Transition {
        switch event {
        case let .requested(call):
            let query =
                (call.arguments["query"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
            guard !query.isEmpty else {
                return Transition(
                    snapshot: Snapshot(
                        state: .failed(
                            message: "The search query was empty."
                        )
                    ),
                    effect: .respond(
                        toolResponse(
                            for: call,
                            payload: [
                                "status": "error",
                                "error": "The search query was empty.",
                            ]
                        )
                    )
                )
            }
            return Transition(
                snapshot: Snapshot(
                    state: .searching(query: query),
                    pendingCall: call
                ),
                effect: .search(call, query: query)
            )

        case let .succeeded(call, results):
            guard snapshot.pendingCall == call else {
                return Transition(snapshot: snapshot)
            }
            let query: String
            if case let .searching(activeQuery) = snapshot.state {
                query = activeQuery
            } else {
                query = ""
            }
            return Transition(
                snapshot: Snapshot(
                    state: .showingResults(
                        query: query,
                        results: results
                    )
                ),
                effect: .respond(
                    toolResponse(
                        for: call,
                        payload: [
                            "status": "ok",
                            "query": query,
                            "results": results.map {
                                [
                                    "title": $0.title,
                                    "url": $0.url,
                                    "snippet": $0.snippet,
                                ]
                            },
                        ]
                    )
                )
            )

        case let .failed(call, message):
            guard snapshot.pendingCall == call else {
                return Transition(snapshot: snapshot)
            }
            return Transition(
                snapshot: Snapshot(
                    state: .failed(message: message)
                ),
                effect: .respond(
                    toolResponse(
                        for: call,
                        payload: [
                            "status": "error",
                            "error": message,
                        ]
                    )
                )
            )

        case .dismissed, .cancelled:
            return Transition(snapshot: Snapshot())
        }
    }

    private func run(_ effect: Effect) {
        switch effect {
        case let .search(call, query):
            searchTask?.cancel()
            searchTask = Task { [weak self, transport] in
                guard let self else {
                    return
                }
                do {
                    let results = try await transport.search(query)
                    try Task.checkCancellation()
                    send(.succeeded(call, results))
                } catch is CancellationError {
                    return
                } catch {
                    let message =
                        (error as? SearchFailure)?.message
                        ?? error.localizedDescription
                    send(.failed(call, message))
                }
            }
        case let .respond(response):
            onToolResponse?(response)
        }
    }

    private static func toolResponse(
        for call: LiveConversationMachine.ToolCall,
        payload: [String: Any]
    ) -> LiveConversationMachine.ToolResponse {
        let data =
            (try? JSONSerialization.data(withJSONObject: payload))
            ?? Data("{}".utf8)
        return LiveConversationMachine.ToolResponse(
            name: call.name,
            callId: call.callId,
            contentId: call.contentId,
            responseJSON:
                String(data: data, encoding: .utf8) ?? "{}"
        )
    }
}
