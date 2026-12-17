package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SearchMachineInstrumentedTest {
    @Test
    fun webViewSearchReturnsResults() =
        runBlocking(Dispatchers.Default) {
            val context =
                InstrumentationRegistry
                    .getInstrumentation()
                    .targetContext
            val response = CompletableDeferred<LiveToolResponse>()
            val machine =
                withContext(Dispatchers.Main) {
                    SearchMachine(
                        scope =
                            CoroutineScope(
                                Dispatchers.Main + SupervisorJob()
                            ),
                        context = context,
                        onToolResponse = { response.complete(it) }
                    )
                }
            val call =
                LiveToolCall(
                    name = SearchMachine.TOOL_NAME,
                    callId = "call-1",
                    argumentsJson =
                        """{"query":"latest stable Swift version"}"""
                )
            withContext(Dispatchers.Main) {
                machine.send(SearchMachine.Event.Requested(call))
            }
            val result =
                withTimeout(60_000) { response.await() }
            val payload =
                kotlinx.serialization.json.Json
                    .parseToJsonElement(result.responseJson)
                    .jsonObject
            assertEquals(
                "ok",
                payload["status"]?.jsonPrimitive?.contentOrNull
            )
            val results = payload["results"]?.jsonArray
            assertTrue(results?.isNotEmpty() == true)
            println("ANDROID_SEARCH_RESULTS: ${result.responseJson}")
        }
}
