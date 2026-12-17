import Foundation
import Testing
@testable import AgentPleaseFeature

@MainActor
struct SearchMachineTests {
    private let toolCall = LiveConversationMachine.ToolCall(
        name: SearchMachine.toolName,
        callId: "call-1",
        contentId: "content-1",
        arguments: ["query": "latest stable Swift version"]
    )

    private let searchResults = [
        SearchResult(
            title: "Swift 6.4 Released",
            url: "https://www.swift.org/blog/swift-6.4-released/",
            snippet: "Highlights include Swift Build."
        )
    ]

    @Test
    func parsesOrganicResultsAndSkipsAds() {
        let results = SearchTransport.parseDuckDuckGoResults(
            html: searchResultsHTML
        )

        #expect(results.count == 2)
        #expect(results.first?.title == "Swift 6.4 Released")
        #expect(
            results.first?.url
                == "https://www.swift.org/blog/swift-6.4-released/"
        )
        #expect(
            results.first?.snippet
                == "Highlights include Swift Build."
        )
        #expect(results.last?.title == "Swift Releases")
        #expect(
            results.last?.url == "https://github.com/swiftlang/swift"
        )
    }

    @Test
    func requestedSearchStartsSearching() {
        let transition = SearchMachine.transition(
            SearchMachine.Snapshot(),
            on: .requested(toolCall)
        )

        #expect(
            transition.snapshot.state
                == .searching(query: "latest stable Swift version")
        )
        #expect(transition.snapshot.pendingCall == toolCall)
        #expect(
            transition.effect
                == .search(
                    toolCall,
                    query: "latest stable Swift version"
                )
        )
    }

    @Test
    func emptyQueryFailsWithoutSearching() {
        let call = LiveConversationMachine.ToolCall(
            name: SearchMachine.toolName,
            callId: "call-empty",
            arguments: ["query": "  "]
        )
        let transition = SearchMachine.transition(
            SearchMachine.Snapshot(),
            on: .requested(call)
        )

        #expect(
            transition.snapshot.state
                == .failed(message: "The search query was empty.")
        )
        guard case let .respond(response) = transition.effect else {
            Issue.record("Expected a tool response")
            return
        }
        let payload = responsePayload(response)
        #expect(payload?["status"] as? String == "error")
    }

    @Test
    func resultsAreShownAndReturnedToModel() {
        let requested = SearchMachine.transition(
            SearchMachine.Snapshot(),
            on: .requested(toolCall)
        )
        let transition = SearchMachine.transition(
            requested.snapshot,
            on: .succeeded(toolCall, searchResults)
        )

        #expect(
            transition.snapshot.state
                == .showingResults(
                    query: "latest stable Swift version",
                    results: searchResults
                )
        )
        guard case let .respond(response) = transition.effect else {
            Issue.record("Expected a tool response")
            return
        }
        let payload = responsePayload(response)
        #expect(payload?["status"] as? String == "ok")
        #expect(
            payload?["query"] as? String
                == "latest stable Swift version"
        )
        let results = payload?["results"] as? [[String: Any]]
        #expect(results?.count == 1)
        #expect(results?.first?["title"] as? String == "Swift 6.4 Released")
        #expect(
            results?.first?["url"] as? String
                == "https://www.swift.org/blog/swift-6.4-released/"
        )
    }

    @Test
    func failureIsReturnedToModel() {
        let requested = SearchMachine.transition(
            SearchMachine.Snapshot(),
            on: .requested(toolCall)
        )
        let transition = SearchMachine.transition(
            requested.snapshot,
            on: .failed(toolCall, "DuckDuckGo returned HTTP 503.")
        )

        #expect(
            transition.snapshot.state
                == .failed(message: "DuckDuckGo returned HTTP 503.")
        )
        guard case let .respond(response) = transition.effect else {
            Issue.record("Expected a tool response")
            return
        }
        let payload = responsePayload(response)
        #expect(payload?["status"] as? String == "error")
        #expect(
            payload?["error"] as? String
                == "DuckDuckGo returned HTTP 503."
        )
    }

    @Test
    func staleResultsAreIgnored() {
        let requested = SearchMachine.transition(
            SearchMachine.Snapshot(),
            on: .requested(toolCall)
        )
        let otherCall = LiveConversationMachine.ToolCall(
            name: SearchMachine.toolName,
            callId: "call-2",
            arguments: ["query": "another query"]
        )
        let transition = SearchMachine.transition(
            requested.snapshot,
            on: .succeeded(otherCall, searchResults)
        )

        #expect(transition.snapshot == requested.snapshot)
        #expect(transition.effect == nil)
    }

    @Test
    func liveDuckDuckGoReturnsResults() async throws {
        guard
            ProcessInfo.processInfo.environment[
                "RUN_LIVE_SEARCH_TEST"
            ] == "1"
        else {
            return
        }
        let results = try await SearchTransport.live().search(
            "latest stable Swift version"
        )
        print("LIVE_SEARCH_RESULTS: \(results)")
        #expect(!results.isEmpty)
    }

    private func responsePayload(
        _ response: LiveConversationMachine.ToolResponse
    ) -> [String: Any]? {
        guard
            let data = response.responseJSON.data(using: .utf8),
            let payload = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        else {
            return nil
        }
        return payload
    }

    private let searchResultsHTML = #"""
    <html><body>
      <div class="result results_links">
        <h2 class="result__title">
          <a class="result__a" href="https://www.swift.org/blog/swift-6.4-released/">Swift 6.4 Released</a>
        </h2>
        <a class="result__snippet">Highlights include Swift Build.</a>
      </div>
      <div class="result result--ad">
        <h2 class="result__title">
          <a class="result__a" href="https://ads.example/">Advertisement</a>
        </h2>
        <a class="result__snippet">Sponsored result.</a>
      </div>
      <div class="result results_links">
        <h2 class="result__title">
          <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fgithub.com%2Fswiftlang%2Fswift">Swift Releases</a>
        </h2>
        <a class="result__snippet">Swift releases on GitHub.</a>
      </div>
    </body></html>
    """#
}
