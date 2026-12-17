package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class SearchMachineTest {
    private val toolCall =
        LiveToolCall(
            name = SearchMachine.TOOL_NAME,
            callId = "call-1",
            contentId = "content-1",
            argumentsJson =
                """{"query":"latest stable Swift version"}"""
        )

    private val searchResults =
        listOf(
            SearchResult(
                title = "Swift 6.4 Released",
                url = "https://www.swift.org/blog/swift-6.4-released/",
                snippet = "Highlights include Swift Build."
            )
        )

    @Test
    fun parsesOrganicResultsAndSkipsAds() {
        val results =
            SearchMachine.parseDuckDuckGoResults(searchResultsHtml)

        assertEquals(2, results.size)
        assertEquals("Swift 6.4 Released", results[0].title)
        assertEquals(
            "https://www.swift.org/blog/swift-6.4-released/",
            results[0].url
        )
        assertEquals(
            "Highlights include Swift Build.",
            results[0].snippet
        )
        assertEquals("Swift Releases", results[1].title)
        assertEquals(
            "https://github.com/swiftlang/swift",
            results[1].url
        )
    }

    @Test
    fun requestedSearchStartsSearching() {
        val transition =
            SearchMachine.transition(
                SearchMachine.Snapshot(),
                SearchMachine.Event.Requested(toolCall)
            )

        assertEquals(
            SearchMachine.State.Searching(
                "latest stable Swift version"
            ),
            transition.snapshot.state
        )
        assertEquals(toolCall, transition.snapshot.pendingCall)
        assertEquals(
            SearchMachine.Effect.Search(
                toolCall,
                "latest stable Swift version"
            ),
            transition.effect
        )
    }

    @Test
    fun emptyQueryFailsWithoutSearching() {
        val call =
            toolCall.copy(
                callId = "call-empty",
                argumentsJson = """{"query":"  "}"""
            )
        val transition =
            SearchMachine.transition(
                SearchMachine.Snapshot(),
                SearchMachine.Event.Requested(call)
            )

        assertEquals(
            SearchMachine.State.Failed(
                "The search query was empty."
            ),
            transition.snapshot.state
        )
        val response =
            (transition.effect as SearchMachine.Effect.Respond)
                .response
        assertEquals(
            "error",
            Json.parseToJsonElement(response.responseJson)
                .jsonObject["status"]
                ?.jsonPrimitive
                ?.contentOrNull
        )
    }

    @Test
    fun resultsAreShownAndReturnedToModel() {
        val requested =
            SearchMachine.transition(
                SearchMachine.Snapshot(),
                SearchMachine.Event.Requested(toolCall)
            )
        val transition =
            SearchMachine.transition(
                requested.snapshot,
                SearchMachine.Event.Succeeded(
                    toolCall,
                    searchResults
                )
            )

        assertEquals(
            SearchMachine.State.ShowingResults(
                "latest stable Swift version",
                searchResults
            ),
            transition.snapshot.state
        )
        val response =
            (transition.effect as SearchMachine.Effect.Respond)
                .response
        val payload =
            Json.parseToJsonElement(response.responseJson).jsonObject
        assertEquals(
            "ok",
            payload["status"]?.jsonPrimitive?.contentOrNull
        )
        assertEquals(
            "latest stable Swift version",
            payload["query"]?.jsonPrimitive?.contentOrNull
        )
        assertEquals(
            "Swift 6.4 Released",
            payload["results"]
                ?.jsonArray
                ?.first()
                ?.jsonObject
                ?.get("title")
                ?.jsonPrimitive
                ?.contentOrNull
        )
    }

    @Test
    fun failureIsReturnedToModel() {
        val requested =
            SearchMachine.transition(
                SearchMachine.Snapshot(),
                SearchMachine.Event.Requested(toolCall)
            )
        val transition =
            SearchMachine.transition(
                requested.snapshot,
                SearchMachine.Event.Failed(
                    toolCall,
                    "DuckDuckGo returned HTTP 503."
                )
            )

        assertEquals(
            SearchMachine.State.Failed(
                "DuckDuckGo returned HTTP 503."
            ),
            transition.snapshot.state
        )
        val response =
            (transition.effect as SearchMachine.Effect.Respond)
                .response
        assertEquals(
            "DuckDuckGo returned HTTP 503.",
            Json.parseToJsonElement(response.responseJson)
                .jsonObject["error"]
                ?.jsonPrimitive
                ?.contentOrNull
        )
    }

    @Test
    fun staleResultsAreIgnored() {
        val requested =
            SearchMachine.transition(
                SearchMachine.Snapshot(),
                SearchMachine.Event.Requested(toolCall)
            )
        val otherCall =
            toolCall.copy(
                callId = "call-2",
                argumentsJson = """{"query":"another query"}"""
            )
        val transition =
            SearchMachine.transition(
                requested.snapshot,
                SearchMachine.Event.Succeeded(
                    otherCall,
                    searchResults
                )
            )

        assertEquals(requested.snapshot, transition.snapshot)
        assertEquals(null, transition.effect)
    }

    @Test
    fun liveDuckDuckGoReturnsResults() = runBlocking {
        assumeTrue(
            System.getenv("RUN_LIVE_SEARCH_TEST") == "1"
        )
        val response = CompletableDeferred<LiveToolResponse>()
        val machine =
            SearchMachine(
                scope = this,
                onToolResponse = { response.complete(it) }
            )
        machine.send(SearchMachine.Event.Requested(toolCall))
        val result = withTimeout(20_000) { response.await() }
        println("LIVE_SEARCH_RESPONSE: ${result.responseJson}")
        assertTrue(result.responseJson.contains("swift.org"))
    }

    private val searchResultsHtml = """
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
    """.trimIndent()
}
