import Foundation
import Observation
import WebKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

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
    case blocked(engine: String, searchURL: URL)
    case httpStatus(engine: String, statusCode: Int, searchURL: URL)
    case noResults(engine: String, searchURL: URL)
    case allEnginesFailed(searchURL: URL)

    public var message: String {
        switch self {
        case let .blocked(engine, _):
            "\(engine) asked for human verification instead of returning results."
        case let .httpStatus(engine, statusCode, _):
            if statusCode > 0 {
                "\(engine) returned HTTP \(statusCode)."
            } else {
                "\(engine) could not load results."
            }
        case let .noResults(engine, _):
            "\(engine) did not return readable search results."
        case .allEnginesFailed:
            "Web search could not retrieve results from any search engine."
        }
    }

    public var searchURL: URL {
        switch self {
        case let .blocked(_, searchURL),
             let .httpStatus(_, _, searchURL),
             let .noResults(_, searchURL),
             let .allEnginesFailed(searchURL):
            searchURL
        }
    }
}

public nonisolated enum SearchEngine: String, CaseIterable, Sendable {
    case bing
    case duckDuckGo
    case google
    case brave

    public var displayName: String {
        switch self {
        case .bing:
            "Bing"
        case .duckDuckGo:
            "DuckDuckGo"
        case .google:
            "Google"
        case .brave:
            "Brave"
        }
    }

    public func searchURL(query: String) -> URL {
        let encodedQuery =
            query.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed
            ) ?? ""
        let urlString: String
        switch self {
        case .bing:
            urlString =
                "https://www.bing.com/search?q=\(encodedQuery)"
        case .duckDuckGo:
            urlString =
                "https://duckduckgo.com/?q=\(encodedQuery)&ia=web"
        case .google:
            urlString =
                "https://www.google.com/search?q=\(encodedQuery)&hl=en"
        case .brave:
            urlString =
                "https://search.brave.com/search?q=\(encodedQuery)"
        }
        return URL(string: urlString)!
    }

    public var readySelector: String {
        switch self {
        case .bing:
            "li.b_algo"
        case .duckDuckGo:
            "[data-testid=result]"
        case .google:
            "div.MjjYud"
        case .brave:
            "[data-type=web]"
        }
    }

    public var extractionScript: String {
        let rootSelector: String
        let snippetSelector: String
        switch self {
        case .bing:
            rootSelector = "li.b_algo"
            snippetSelector = ".b_caption p"
        case .duckDuckGo:
            rootSelector = "[data-testid=result]"
            snippetSelector = "[data-testid=result-snippet]"
        case .google:
            rootSelector = "div.MjjYud"
            snippetSelector = ".VwiC3b"
        case .brave:
            rootSelector = "[data-type=web]"
            snippetSelector = ".snippet-description"
        }
        return """
        (() => {
          const rootSelector = "\(rootSelector)";
          const snippetSelector = "\(snippetSelector)";
          const text = (element) =>
            (element?.innerText || element?.textContent || "").trim();
          const citeToURL = (cite) => {
            const displayURL = cite
              .replace(/\\s*›\\s*/g, "/")
              .replace(/\\s+/g, "");
            return displayURL.startsWith("http")
              ? displayURL
              : `https://${displayURL}`;
          };
          const normalize = (href) => {
            try {
              const url = new URL(href, document.baseURI);
              if (url.hostname.endsWith("duckduckgo.com")
                  && url.pathname === "/l/") {
                return url.searchParams.get("uddg") || url.href;
              }
              if (url.hostname.endsWith("google.com")
                  && url.pathname === "/url") {
                return url.searchParams.get("q")
                  || url.searchParams.get("url")
                  || url.href;
              }
              return url.href;
            } catch {
              return href;
            }
          };
          const results = [];
          for (const root of document.querySelectorAll(rootSelector)) {
            const lines = text(root)
              .split("\\n")
              .map(line => line.trim())
              .filter(Boolean);
            const cite = text(root.querySelector("cite"));
            const urlIndex = lines.findIndex(line =>
              line.includes("›") || line.startsWith("http")
            );
            const urlLine = urlIndex >= 0 ? lines[urlIndex] : "";
            const linkURL = normalize(
              root.querySelector("a[href]")?.href || ""
            );
            const linkHost = (() => {
              try {
                return new URL(linkURL).hostname;
              } catch {
                return "";
              }
            })();
            const searchHosts = [
              "bing.com",
              "duckduckgo.com",
              "google.com",
              "search.brave.com",
            ];
            const isDirectLink = linkURL && !searchHosts.some(host =>
              linkHost === host || linkHost.endsWith(`.${host}`)
            );
            const url = isDirectLink
              ? linkURL
              : (cite
                  ? citeToURL(cite)
                  : (urlLine ? citeToURL(urlLine) : linkURL));
            const title = (urlIndex >= 0
              ? lines.slice(urlIndex + 1)
              : lines
            ).find(line => line && line !== url
              && !line.includes("›")) || "";
            const titleIndex = lines.indexOf(title);
            const snippet = text(root.querySelector(snippetSelector))
              || lines.slice(
                  titleIndex >= 0 ? titleIndex + 1 : 1
                ).join(" ").slice(0, 300);
            if (title && url
                && title.length <= 200
                && !url.includes("google.com/search?")) {
              results.push({ title, url, snippet });
            }
            if (results.length >= 5) {
              break;
            }
          }
          return JSON.stringify(results);
        })()
        """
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
            try await WebViewSearchEngine.search(
                query,
                engines: SearchEngine.allCases
            )
        }
    }

    static func engine(_ engine: SearchEngine) -> SearchTransport {
        SearchTransport { query in
            try await WebViewSearchEngine.search(
                query,
                engines: [engine]
            )
        }
    }

    public static func parseResults(json: String) -> [SearchResult] {
        guard
            let data = json.data(using: .utf8),
            let rawResults = try? JSONSerialization.jsonObject(
                with: data
            ) as? [[String: Any]]
        else {
            return []
        }
        return rawResults.compactMap { result in
            guard
                let title = result["title"] as? String,
                let url = result["url"] as? String,
                !title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty,
                !url.isEmpty
            else {
                return nil
            }
            return SearchResult(
                title: title.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
                url: url,
                snippet: (result["snippet"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}

@MainActor
private final class WebViewSearchEngine: NSObject, WKNavigationDelegate {
    private let engine: SearchEngine
    private let webView: WKWebView
    private var hostWindow: AnyObject?
    private var didFinishNavigation = false
    private var navigationError: Error?
    private var httpStatusCode: Int?

    private init(engine: SearchEngine) {
        self.engine = engine
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        self.webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 844),
            configuration: configuration
        )
        super.init()
        webView.navigationDelegate = self
        webView.customUserAgent = Self.userAgent
        #if os(iOS)
        if let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first {
            let window = UIWindow(windowScene: windowScene)
            window.frame = CGRect(
                x: 0,
                y: 0,
                width: 390,
                height: 844
            )
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(webView)
            self.hostWindow = window
        } else {
            self.hostWindow = nil
        }
        #elseif os(macOS)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 390, height: 844),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(webView)
        self.hostWindow = window
        #else
        self.hostWindow = nil
        #endif
    }

    static func search(
        _ query: String,
        engines: [SearchEngine]
    ) async throws -> [SearchResult] {
        var lastError: SearchFailure?
        for engine in engines {
            let searchURL = engine.searchURL(query: query)
            do {
                let results =
                    try await WebViewSearchEngine(
                        engine: engine
                    ).run(query)
                if !results.isEmpty {
                    return results
                }
                lastError = .noResults(
                    engine: engine.displayName,
                    searchURL: searchURL
                )
            } catch let failure as SearchFailure {
                lastError = failure
            } catch {
                lastError = .httpStatus(
                    engine: engine.displayName,
                    statusCode: -1,
                    searchURL: searchURL
                )
            }
        }
        throw lastError ?? .allEnginesFailed(
            searchURL: (engines.first ?? .bing).searchURL(query: query)
        )
    }

    private func run(_ query: String) async throws -> [SearchResult] {
        let searchURL = engine.searchURL(query: query)
        webView.load(URLRequest(url: searchURL))
        try await waitForNavigation(searchURL: searchURL)
        if let navigationError {
            throw navigationError
        }
        if let httpStatusCode, !(200..<400).contains(httpStatusCode) {
            throw SearchFailure.httpStatus(
                engine: engine.displayName,
                statusCode: httpStatusCode,
                searchURL: searchURL
            )
        }
        let foundResults = try await waitForResults()
        if !foundResults {
            if try await isChallengePage() {
                throw SearchFailure.blocked(
                    engine: engine.displayName,
                    searchURL: searchURL
                )
            }
            throw SearchFailure.noResults(
                engine: engine.displayName,
                searchURL: searchURL
            )
        }
        let json = try await webView.evaluateJavaScript(
            engine.extractionScript
        ) as? String ?? "[]"
        let results = SearchTransport.parseResults(json: json)
        if results.isEmpty {
            throw SearchFailure.noResults(
                engine: engine.displayName,
                searchURL: searchURL
            )
        }
        return results
    }

    private func waitForNavigation(
        searchURL: URL
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !didFinishNavigation {
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline {
                throw SearchFailure.noResults(
                    engine: engine.displayName,
                    searchURL: searchURL
                )
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func waitForResults() async throws -> Bool {
        let selector = engine.readySelector
        for _ in 0..<48 {
            let value = try await webView.evaluateJavaScript(
                "document.querySelector(\(Self.quoted(selector))) !== null"
            )
            let found: Bool
            if let number = value as? NSNumber {
                found = number.boolValue
            } else {
                found = value as? Bool ?? false
            }
            if found {
                return true
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    private static func quoted(_ value: String) -> String {
        let data = try? JSONSerialization.data(
            withJSONObject: [value]
        )
        let json =
            data.flatMap { String(data: $0, encoding: .utf8) }
            ?? "[\"\"]"
        return String(json.dropFirst().dropLast())
    }

    private func isChallengePage() async throws -> Bool {
        let value = try await webView.evaluateJavaScript(
            """
            (() => {
              const text = (document.body?.innerText || "").toLowerCase();
              const title = (document.title || "").toLowerCase();
              return title.includes("captcha")
                || title.includes("verification required")
                || text.includes("complete the following challenge")
                || text.includes("bots use duckduckgo")
                || text.includes("unusual traffic")
                || text.includes("verify you are human");
            })()
            """
        ) as? Bool ?? false
        return value
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        Task { @MainActor in
            didFinishNavigation = true
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor in
            navigationError = error
            didFinishNavigation = true
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor in
            navigationError = error
            didFinishNavigation = true
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        if let response = navigationResponse.response as? HTTPURLResponse {
            await MainActor.run {
                httpStatusCode = response.statusCode
            }
        }
        return .allow
    }

    nonisolated func webViewWebContentProcessDidTerminate(
        _ webView: WKWebView
    ) {
        Task { @MainActor in
            navigationError = SearchFailure.allEnginesFailed(
                searchURL: engine.searchURL(query: "")
            )
            didFinishNavigation = true
        }
    }

    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 "
        + "Mobile/15E148 Safari/604.1"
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
        case failed(message: String, searchURL: URL?)
    }

    public nonisolated enum Event: Equatable, Sendable {
        case requested(LiveConversationMachine.ToolCall)
        case succeeded(
            LiveConversationMachine.ToolCall,
            [SearchResult]
        )
        case failed(
            LiveConversationMachine.ToolCall,
            String,
            URL?
        )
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
                            message: "The search query was empty.",
                            searchURL: nil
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

        case let .failed(call, message, searchURL):
            guard snapshot.pendingCall == call else {
                return Transition(snapshot: snapshot)
            }
            return Transition(
                snapshot: Snapshot(
                    state: .failed(
                        message: message,
                        searchURL: searchURL
                    )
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
                    let failure = error as? SearchFailure
                    let message =
                        failure?.message ?? error.localizedDescription
                    send(
                        .failed(
                            call,
                            message,
                            failure?.searchURL
                        )
                    )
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
