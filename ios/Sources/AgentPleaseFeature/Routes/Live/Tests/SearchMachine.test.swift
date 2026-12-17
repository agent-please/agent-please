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
    func parsesExtractedResultsAndDropsIncompleteEntries() {
        let results = SearchTransport.parseResults(
            json: searchResultsJSON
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
                == .failed(
                    message: "The search query was empty.",
                    searchURL: nil
                )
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
            on: .failed(
                toolCall,
                "DuckDuckGo returned HTTP 503.",
                URL(string: "https://duckduckgo.com")
            )
        )

        #expect(
            transition.snapshot.state
                == .failed(
                    message: "DuckDuckGo returned HTTP 503.",
                    searchURL: URL(string: "https://duckduckgo.com")
                )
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
    func liveWebSearchReturnsResults() async throws {
        guard
            ProcessInfo.processInfo.environment[
                "RUN_LIVE_SEARCH_TEST"
            ] == "1"
        else {
            return
        }
        var successfulEngines = 0
        for engine in SearchEngine.allCases {
            do {
                let results =
                    try await SearchTransport.engine(engine).search(
                        "latest stable Swift version"
                    )
                print("LIVE_SEARCH_RESULTS engine=\(engine): \(results)")
                if !results.isEmpty {
                    successfulEngines += 1
                }
            } catch {
                print("LIVE_SEARCH_FAILURE engine=\(engine): \(error)")
            }
        }
        #expect(successfulEngines > 0)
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

    private let searchResultsJSON = #"""
    [
      {
        "title": "Swift 6.4 Released",
        "url": "https://www.swift.org/blog/swift-6.4-released/",
        "snippet": "Highlights include Swift Build."
      },
      {
        "title": "",
        "url": "https://ads.example/",
        "snippet": "Incomplete result"
      },
      {
        "title": "Swift Releases",
        "url": "https://github.com/swiftlang/swift",
        "snippet": "Swift releases on GitHub."
      }
    ]
    """#
}
