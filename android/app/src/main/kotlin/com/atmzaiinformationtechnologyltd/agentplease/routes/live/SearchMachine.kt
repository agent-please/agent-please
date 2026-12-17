package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.FormBody
import okhttp3.OkHttpClient
import okhttp3.Request
import org.jsoup.Jsoup
import java.io.IOException
import java.net.URI
import java.net.URLDecoder
import java.util.concurrent.TimeUnit

data class SearchResult(
    val title: String,
    val url: String,
    val snippet: String
)

private sealed class SearchException(message: String) :
    IOException(message) {
    data object Blocked : SearchException(
        "DuckDuckGo returned its bot check instead of search results."
    )

    data class HttpStatus(val statusCode: Int) : SearchException(
        "DuckDuckGo returned HTTP $statusCode."
    )
}

class SearchMachine(
    private val scope: CoroutineScope,
    client: OkHttpClient = OkHttpClient(),
    private val search: suspend (String) -> List<SearchResult> = {
            query ->
        duckDuckGoSearch(client, query)
    },
    private val onToolResponse: (LiveToolResponse) -> Unit = {}
) {
    sealed interface State {
        data object Idle : State
        data class Searching(val query: String) : State
        data class ShowingResults(
            val query: String,
            val results: List<SearchResult>
        ) : State
        data class Failed(val message: String) : State
    }

    sealed interface Event {
        data class Requested(val call: LiveToolCall) : Event
        data class Succeeded(
            val call: LiveToolCall,
            val results: List<SearchResult>
        ) : Event
        data class Failed(
            val call: LiveToolCall,
            val message: String
        ) : Event
        data object Dismissed : Event
        data object Cancelled : Event
    }

    sealed interface Effect {
        data class Search(
            val call: LiveToolCall,
            val query: String
        ) : Effect
        data class Respond(
            val response: LiveToolResponse
        ) : Effect
    }

    data class Snapshot(
        val state: State = State.Idle,
        val pendingCall: LiveToolCall? = null
    )

    data class Transition(
        val snapshot: Snapshot,
        val effect: Effect? = null
    )

    var state by mutableStateOf<State>(State.Idle)
        private set

    private var snapshot = Snapshot()
    private var searchJob: Job? = null

    fun send(event: Event) {
        if (event is Event.Cancelled) {
            searchJob?.cancel()
            searchJob = null
        }
        val transition = transition(snapshot, event)
        snapshot = transition.snapshot
        state = transition.snapshot.state
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        when (effect) {
            is Effect.Search -> {
                searchJob?.cancel()
                searchJob = scope.launch {
                    try {
                        val results = search(effect.query)
                        ensureActive()
                        send(Event.Succeeded(effect.call, results))
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (error: Throwable) {
                        send(
                            Event.Failed(
                                effect.call,
                                error.message
                                    ?: "The web search failed."
                            )
                        )
                    }
                }
            }
            is Effect.Respond -> onToolResponse(effect.response)
        }
    }

    companion object {
        const val TOOL_NAME = "web_search"
        const val TOOL_DESCRIPTION =
            "Search the web for current information. Use this when the " +
                "user asks about recent events, current facts, products, " +
                "documentation, or anything that may have changed after " +
                "your training data. Return concise answers grounded in " +
                "the search results and cite the relevant sources."

        private const val USER_AGENT =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) " +
                "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 " +
                "Mobile/15E148 Safari/604.1"

        fun transition(
            snapshot: Snapshot,
            event: Event
        ): Transition =
            when (event) {
                is Event.Requested -> {
                    val query =
                        (event.call.arguments()
                            ?.get("query") as? JsonPrimitive)
                            ?.contentOrNull
                            ?.trim()
                            .orEmpty()
                    if (query.isEmpty()) {
                        Transition(
                            Snapshot(
                                State.Failed(
                                    "The search query was empty."
                                )
                            ),
                            Effect.Respond(
                                toolResponse(
                                    event.call,
                                    buildJsonObject {
                                        put("status", "error")
                                        put(
                                            "error",
                                            "The search query was empty."
                                        )
                                    }
                                )
                            )
                        )
                    } else {
                        Transition(
                            Snapshot(
                                State.Searching(query),
                                event.call
                            ),
                            Effect.Search(event.call, query)
                        )
                    }
                }
                is Event.Succeeded -> {
                    if (snapshot.pendingCall != event.call) {
                        Transition(snapshot)
                    } else {
                        val query =
                            (snapshot.state as? State.Searching)
                                ?.query
                                .orEmpty()
                        Transition(
                            Snapshot(
                                State.ShowingResults(
                                    query,
                                    event.results
                                )
                            ),
                            Effect.Respond(
                                toolResponse(
                                    event.call,
                                    buildJsonObject {
                                        put("status", "ok")
                                        put("query", query)
                                        put(
                                            "results",
                                            buildJsonArray {
                                                event.results.forEach {
                                                    result ->
                                                    add(
                                                        buildJsonObject {
                                                            put(
                                                                "title",
                                                                result.title
                                                            )
                                                            put(
                                                                "url",
                                                                result.url
                                                            )
                                                            put(
                                                                "snippet",
                                                                result.snippet
                                                            )
                                                        }
                                                    )
                                                }
                                            }
                                        )
                                    }
                                )
                            )
                        )
                    }
                }
                is Event.Failed -> {
                    if (snapshot.pendingCall != event.call) {
                        Transition(snapshot)
                    } else {
                        Transition(
                            Snapshot(
                                State.Failed(event.message)
                            ),
                            Effect.Respond(
                                toolResponse(
                                    event.call,
                                    buildJsonObject {
                                        put("status", "error")
                                        put("error", event.message)
                                    }
                                )
                            )
                        )
                    }
                }
                Event.Dismissed,
                Event.Cancelled -> Transition(Snapshot())
            }

        fun parseDuckDuckGoResults(
            html: String,
            limit: Int = 5
        ): List<SearchResult> {
            val document = Jsoup.parse(html)
            return document
                .select("div.result:not(.result--ad)")
                .mapNotNull { element ->
                    val anchor =
                        element.selectFirst("a.result__a")
                            ?: return@mapNotNull null
                    val title = anchor.text().trim()
                    val rawUrl = anchor.attr("href").trim()
                    if (title.isEmpty() || rawUrl.isEmpty()) {
                        return@mapNotNull null
                    }
                    val snippet =
                        element
                            .selectFirst(
                                "a.result__snippet, .result__snippet"
                            )
                            ?.text()
                            ?.trim()
                            .orEmpty()
                    SearchResult(
                        title = title,
                        url = normalizeResultUrl(rawUrl),
                        snippet = snippet
                    )
                }
                .take(limit)
        }

        private suspend fun duckDuckGoSearch(
            client: OkHttpClient,
            query: String
        ): List<SearchResult> =
            withContext(Dispatchers.IO) {
                // * DuckDuckGo returns a 202 bot challenge for GETs and
                // some mobile browser user agents. A POST with mobile
                // Safari's user agent is the device-side request that
                // returns results.
                val request = Request.Builder()
                    .url("https://html.duckduckgo.com/html/")
                    .post(FormBody.Builder().add("q", query).build())
                    .header("User-Agent", USER_AGENT)
                    .header(
                        "Accept",
                        "text/html,application/xhtml+xml"
                    )
                    .build()
                val boundedClient =
                    client.newBuilder()
                        .callTimeout(15, TimeUnit.SECONDS)
                        .readTimeout(15, TimeUnit.SECONDS)
                        .build()
                boundedClient.newCall(request).execute().use { response ->
                    val html = response.body.string()
                    if (response.code == 202 ||
                        html.contains(
                            "complete the following challenge",
                            ignoreCase = true
                        ) ||
                        html.contains(
                            "bots use DuckDuckGo",
                            ignoreCase = true
                        )
                    ) {
                        throw SearchException.Blocked
                    }
                    if (!response.isSuccessful) {
                        throw SearchException.HttpStatus(
                            response.code
                        )
                    }
                    parseDuckDuckGoResults(html)
                }
            }

        private fun normalizeResultUrl(rawUrl: String): String {
            val resolved =
                if (rawUrl.startsWith("//")) {
                    "https:$rawUrl"
                } else {
                    rawUrl
                }
            return try {
                val uri = URI(resolved)
                if (uri.host?.endsWith("duckduckgo.com") == true &&
                    uri.path == "/l/"
                ) {
                    uri.query
                        .orEmpty()
                        .split("&")
                        .firstOrNull {
                            it.substringBefore("=") == "uddg"
                        }
                        ?.substringAfter("=", "")
                        ?.let {
                            URLDecoder.decode(it, "UTF-8")
                        }
                        ?.takeIf { it.isNotBlank() }
                        ?: resolved
                } else {
                    resolved
                }
            } catch (_: Exception) {
                resolved
            }
        }

        private fun toolResponse(
            call: LiveToolCall,
            payload: JsonObject
        ): LiveToolResponse =
            LiveToolResponse(
                name = call.name,
                callId = call.callId,
                contentId = call.contentId,
                responseJson = Json.encodeToString(
                    JsonObject.serializer(),
                    payload
                )
            )
    }
}
