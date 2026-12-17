package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.annotation.SuppressLint
import android.content.Context
import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.json.JSONObject
import java.io.IOException
import java.net.URLEncoder
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

data class SearchResult(
    val title: String,
    val url: String,
    val snippet: String
)

private class SearchException(
    val engine: String,
    val statusCode: Int?,
    val searchUrl: String,
    message: String
) : IOException(message)

private enum class SearchEngine(
    val displayName: String,
    private val baseUrl: String,
    val rootSelector: String,
    private val snippetSelector: String
) {
    Bing(
        "Bing",
        "https://www.bing.com/search?q=",
        "li.b_algo",
        ".b_caption p"
    ),
    DuckDuckGo(
        "DuckDuckGo",
        "https://duckduckgo.com/?ia=web&q=",
        "[data-testid=result]",
        "[data-testid=result-snippet]"
    ),
    Google(
        "Google",
        "https://www.google.com/search?hl=en&q=",
        "div.MjjYud",
        ".VwiC3b"
    ),
    Brave(
        "Brave",
        "https://search.brave.com/search?q=",
        "[data-type=web]",
        ".snippet-description"
    );

    fun searchUrl(query: String): String =
        baseUrl + URLEncoder.encode(query, "UTF-8")

    fun extractionScript(): String =
        """
        (() => {
          const rootSelector = "$rootSelector";
          const snippetSelector = "$snippetSelector";
          const text = (element) =>
            (element?.innerText || element?.textContent || "").trim();
          const citeToURL = (cite) => {
            const displayURL = cite
              .replace(/\s*›\s*/g, "/")
              .replace(/\s+/g, "");
            return displayURL.startsWith("http")
              ? displayURL
              : "https://" + displayURL;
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
              .split("\n")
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
              linkHost === host || linkHost.endsWith("." + host)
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
        """.trimIndent()
}

class SearchMachine(
    private val scope: CoroutineScope,
    context: Context? = null,
    search: (suspend (String) -> List<SearchResult>)? = null,
    private val onToolResponse: (LiveToolResponse) -> Unit = {}
) {
    sealed interface State {
        data object Idle : State
        data class Searching(val query: String) : State
        data class ShowingResults(
            val query: String,
            val results: List<SearchResult>
        ) : State
        data class Failed(
            val message: String,
            val searchUrl: String? = null
        ) : State
    }

    sealed interface Event {
        data class Requested(val call: LiveToolCall) : Event
        data class Succeeded(
            val call: LiveToolCall,
            val results: List<SearchResult>
        ) : Event
        data class Failed(
            val call: LiveToolCall,
            val message: String,
            val searchUrl: String? = null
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
    private val search: suspend (String) -> List<SearchResult> =
        search ?: { query ->
            webViewSearch(scope, context, query)
        }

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
                        val failure = error as? SearchException
                        send(
                            Event.Failed(
                                effect.call,
                                failure?.message
                                    ?: error.message
                                    ?: "The web search failed.",
                                failure?.searchUrl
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
            "Mozilla/5.0 (Linux; Android 16; Pixel 9) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/138.0.0.0 Mobile Safari/537.36"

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
                                State.Failed(
                                    event.message,
                                    event.searchUrl
                                )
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

        fun parseResults(json: String): List<SearchResult> {
            val raw =
                try {
                    val element = Json.parseToJsonElement(json)
                    if (element is JsonPrimitive && element.isString) {
                        element.content
                    } else {
                        json
                    }
                } catch (_: Throwable) {
                    json
                }
            val array =
                try {
                    Json.parseToJsonElement(raw).jsonArray
                } catch (_: Throwable) {
                    return emptyList()
                }
            return array.mapNotNull { element ->
                val item = element.jsonObject
                val title =
                    item["title"]
                        ?.jsonPrimitive
                        ?.contentOrNull
                        ?.trim()
                        .orEmpty()
                val url =
                    item["url"]
                        ?.jsonPrimitive
                        ?.contentOrNull
                        ?.trim()
                        .orEmpty()
                if (title.isEmpty() || url.isEmpty()) {
                    null
                } else {
                    SearchResult(
                        title = title,
                        url = url,
                        snippet =
                            item["snippet"]
                                ?.jsonPrimitive
                                ?.contentOrNull
                                ?.trim()
                                .orEmpty()
                    )
                }
            }
        }

        private suspend fun webViewSearch(
            scope: CoroutineScope,
            context: Context?,
            query: String
        ): List<SearchResult> {
            val appContext =
                context ?: throw SearchException(
                    "Web search",
                    null,
                    SearchEngine.Bing.searchUrl(query),
                    "Web search is unavailable without an Android context."
                )
            var lastFailure: SearchException? = null
            for (engine in SearchEngine.entries) {
                val searchUrl = engine.searchUrl(query)
                try {
                    val results =
                        searchWithEngine(
                            scope,
                            appContext,
                            engine,
                            query
                        )
                    if (results.isNotEmpty()) {
                        return results
                    }
                    lastFailure = SearchException(
                        engine.displayName,
                        null,
                        searchUrl,
                        "${engine.displayName} did not return readable results."
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: SearchException) {
                    lastFailure = failure
                } catch (_: Throwable) {
                    lastFailure = SearchException(
                        engine.displayName,
                        null,
                        searchUrl,
                        "${engine.displayName} could not load results."
                    )
                }
            }
            throw lastFailure ?: SearchException(
                "Web search",
                null,
                SearchEngine.Bing.searchUrl(query),
                "Web search could not retrieve results."
            )
        }

        @SuppressLint("SetJavaScriptEnabled")
        private suspend fun searchWithEngine(
            scope: CoroutineScope,
            context: Context,
            engine: SearchEngine,
            query: String
        ): List<SearchResult> =
            withContext(Dispatchers.Main) {
                val searchUrl = engine.searchUrl(query)
                val webView = WebView(context)
                webView.settings.javaScriptEnabled = true
                webView.settings.domStorageEnabled = true
                webView.settings.userAgentString = USER_AGENT
                webView.layoutParams = ViewGroup.LayoutParams(
                    1080,
                    1920
                )
                webView.measure(
                    View.MeasureSpec.makeMeasureSpec(
                        1080,
                        View.MeasureSpec.EXACTLY
                    ),
                    View.MeasureSpec.makeMeasureSpec(
                        1920,
                        View.MeasureSpec.EXACTLY
                    )
                )
                webView.layout(0, 0, 1080, 1920)

                suspendCancellableCoroutine { continuation ->
                    var completed = false
                    var destroyed = false
                    var httpStatus: Int? = null

                    fun cleanup() {
                        if (destroyed) return
                        destroyed = true
                        webView.stopLoading()
                        webView.destroy()
                    }

                    continuation.invokeOnCancellation {
                        webView.post { cleanup() }
                    }

                    webView.webViewClient =
                        object : WebViewClient() {
                            override fun onPageFinished(
                                view: WebView,
                                url: String
                            ) {
                                if (completed) return
                                scope.launch {
                                    try {
                                        val found =
                                            waitForSelector(
                                                view,
                                                engine.rootSelector
                                            )
                                        if (!found) {
                                            val blocked =
                                                isChallengePage(view)
                                            throw SearchException(
                                                engine.displayName,
                                                httpStatus,
                                                searchUrl,
                                                if (blocked) {
                                                    "${engine.displayName} " +
                                                        "asked for human " +
                                                        "verification."
                                                } else {
                                                    "${engine.displayName} " +
                                                        "did not return " +
                                                        "readable results."
                                                }
                                            )
                                        }
                                        val json =
                                            evaluateJavascript(
                                                view,
                                                engine.extractionScript()
                                            ) ?: "[]"
                                        val results =
                                            parseResults(json)
                                        if (results.isEmpty()) {
                                            throw SearchException(
                                                engine.displayName,
                                                httpStatus,
                                                searchUrl,
                                                "${engine.displayName} " +
                                                    "did not return " +
                                                    "readable results."
                                            )
                                        }
                                        if (continuation.isActive &&
                                            !completed
                                        ) {
                                            completed = true
                                            continuation.resume(
                                                results
                                            )
                                            cleanup()
                                        }
                                    } catch (error: Throwable) {
                                        if (continuation.isActive &&
                                            !completed
                                        ) {
                                            completed = true
                                            continuation
                                                .resumeWithException(
                                                    error
                                                )
                                            cleanup()
                                        }
                                    }
                                }
                            }

                            override fun onReceivedError(
                                view: WebView,
                                request: WebResourceRequest,
                                error: WebResourceError
                            ) {
                                if (request.isForMainFrame &&
                                    continuation.isActive &&
                                    !completed
                                ) {
                                    completed = true
                                    continuation.resumeWithException(
                                        SearchException(
                                            engine.displayName,
                                            httpStatus,
                                            searchUrl,
                                            error.description.toString()
                                        )
                                    )
                                    cleanup()
                                }
                            }

                            override fun onReceivedHttpError(
                                view: WebView,
                                request: WebResourceRequest,
                                errorResponse: WebResourceResponse
                            ) {
                                if (request.isForMainFrame) {
                                    httpStatus =
                                        errorResponse.statusCode
                                }
                            }
                        }
                    webView.loadUrl(searchUrl)
                    scope.launch {
                        delay(15_000)
                        if (continuation.isActive && !completed) {
                            completed = true
                            continuation.resumeWithException(
                                SearchException(
                                    engine.displayName,
                                    httpStatus,
                                    searchUrl,
                                    "${engine.displayName} timed out."
                                )
                            )
                            cleanup()
                        }
                    }
                }
            }

        private suspend fun waitForSelector(
            webView: WebView,
            selector: String
        ): Boolean {
            repeat(48) {
                val value =
                    evaluateJavascript(
                        webView,
                        "document.querySelector("
                            + JSONObject.quote(selector)
                            + ") !== null"
                    )
                if (value == "true") {
                    return true
                }
                delay(250)
            }
            return false
        }

        private suspend fun isChallengePage(
            webView: WebView
        ): Boolean {
            val value =
                evaluateJavascript(
                    webView,
                    """
                    (() => {
                      const text = (document.body?.innerText || "")
                        .toLowerCase();
                      const title = (document.title || "").toLowerCase();
                      return title.includes("captcha")
                        || title.includes("verification required")
                        || text.includes(
                          "complete the following challenge"
                        )
                        || text.includes("bots use duckduckgo")
                        || text.includes("unusual traffic")
                        || text.includes("verify you are human");
                    })()
                    """.trimIndent()
                )
            return value == "true"
        }

        private suspend fun evaluateJavascript(
            webView: WebView,
            script: String
        ): String? =
            suspendCancellableCoroutine { continuation ->
                webView.evaluateJavascript(script) { value ->
                    continuation.resume(value)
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
