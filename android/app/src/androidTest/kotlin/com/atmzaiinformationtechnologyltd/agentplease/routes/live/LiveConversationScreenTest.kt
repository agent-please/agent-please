package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.provider.DocumentsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotDisplayed
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveProvider
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveRelayWebSocketTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveSessionResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.LiveRelayWebSocketTransport as GeneratedLiveRelayWebSocketTransport
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LiveConversationScreenTest {
    @get:Rule
    val composeTestRule = createComposeRule()

    @Test
    fun artifactRationaleOffersReconnectAndNotNow() {
        val actions = mutableListOf<String>()
        composeTestRule.setContent {
            AgentPleaseTheme {
                ArtifactWorkingFolderDialog(
                    reconnect = true,
                    filename = "notes.md",
                    onChoose = { actions.add("reconnect") },
                    onDecline = { actions.add("decline") }
                )
            }
        }
        composeTestRule.onNodeWithText("Reconnect your working folder").assertExists()
        composeTestRule.onNodeWithText("notes.md", substring = true).assertExists()
        composeTestRule.onNodeWithText("Not now").performClick()
        composeTestRule.onNodeWithText("Reconnect").performClick()
        composeTestRule.runOnIdle { assertEquals(listOf("decline", "reconnect"), actions) }
    }

    @Test
    fun historyShowsPersistedToolActivityInline() {
        val conversation = ConversationRecord(
            id = "fixture", userId = "test-user", provider = "vertex-gemini",
            createdAt = 1, updatedAt = 2,
            messages = listOf(
                ConversationMessage("user", "Update the notes"),
                ConversationMessage("tool", "Update artifact — Started"),
                ConversationMessage("tool", "Update artifact — Succeeded")
            )
        )
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val store = ManagedConversationStore(context)
        store.save(conversation)
        try {
            val restored = store.list(conversation.userId).single { it.id == conversation.id }
            composeTestRule.setContent {
                AgentPleaseTheme {
                    ConversationDetailScreen(conversation = restored, onDelete = {}, onContinue = {}, onBack = {})
                }
            }
            composeTestRule.onNodeWithText("You").assertExists()
            composeTestRule.onNodeWithText("Update artifact — Started").assertExists()
            composeTestRule.onNodeWithText("Update artifact — Succeeded").assertExists()
        } finally {
            store.delete(conversation.userId, conversation.id)
        }
    }

    @Test
    fun longSavedConversationOpensAtItsLatestMessage() {
        val conversation = ConversationRecord(
            id = "long-transcript", userId = "test-user", provider = "vertex-gemini",
            createdAt = 1, updatedAt = 2,
            messages = listOf(ConversationMessage("user", "Long conversation")) +
                List(40) { index -> ConversationMessage("assistant", "Saved message $index") }
        )
        composeTestRule.setContent {
            AgentPleaseTheme {
                ConversationDetailScreen(conversation = conversation, onDelete = {}, onContinue = {}, onBack = {})
            }
        }

        composeTestRule.onNodeWithText("Saved message 39").assertIsDisplayed()
        composeTestRule.onNodeWithText("Saved message 0").assertIsNotDisplayed()
        composeTestRule.onNode(hasScrollToIndexAction()).performScrollToIndex(40)
        composeTestRule.onNodeWithText("Saved message 0").assertIsDisplayed()
    }

    @Test
    fun sharesARealFolderAndRunsFileTools() = runBlocking {
        val scope = CoroutineScope(Dispatchers.Main)
        val announcements = Channel<FolderSharingMachine.SharedFolder>(Channel.UNLIMITED)
        val responses = Channel<LiveToolResponse>(Channel.UNLIMITED)
        lateinit var machine: FolderSharingMachine
        val fixtureName = "agent-please-test-${UUID.randomUUID()}.txt"
        composeTestRule.mainClock.autoAdvance = false
        try {
        composeTestRule.setContent {
            val context = LocalContext.current.applicationContext
            val folderSharing = androidx.compose.runtime.remember {
                FolderSharingMachine(
                    scope = scope,
                    actors = liveFolderSharingActors(context),
                    onToolResponse = { responses.trySend(it) },
                    onFolderShared = { announcements.trySend(it) }
                ).also { machine = it }
            }
            val sharing by folderSharing.state.collectAsState()
            val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
                if (uri != null) folderSharing.send(FolderSharingMachine.Event.FolderPicked(uri.toString()))
            }
            AgentPleaseTheme {
                LiveConversationScreen(
                    state = LiveConversationMachine.State.Listening(
                        LiveConversationMachine.State.Conversation(
                            session = LiveSessionResponse(
                                sessionId = "test-session",
                                provider = LiveProvider.vertexMinusGemini,
                                transport = LiveTransport(
                                    actualInstance = LiveRelayWebSocketTransport(
                                        type = GeneratedLiveRelayWebSocketTransport.Type.relayPeriodWebsocket,
                                        url = "wss://example.invalid/live"
                                    )
                                )
                            )
                        )
                    ),
                    sharedFolderNames = sharing.grants.map { it.folder.name },
                    onShareFolder = {
                        picker.launch(DocumentsContract.buildDocumentUri(
                            "com.android.externalstorage.documents", "primary:Documents"
                        ))
                    },
                    onEvent = {},
                    onBack = {}
                )
            }
        }

        composeTestRule.mainClock.advanceTimeByFrame()
        composeTestRule.onNodeWithContentDescription("Share a folder").performClick()
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        val useFolder = requireNotNull(device.wait(
            Until.findObject(By.text(java.util.regex.Pattern.compile("Use this folder", java.util.regex.Pattern.CASE_INSENSITIVE))),
            10_000
        )) {
            java.io.ByteArrayOutputStream().use { output ->
                device.dumpWindowHierarchy(output)
                "The folder picker did not offer confirmation: ${output.toString(Charsets.UTF_8.name())}"
            }
        }
        useFolder.click()
        val allow = device.findObject(androidx.test.uiautomator.UiSelector().textMatches("(?i)^allow$"))
        assertTrue("The folder grant confirmation did not appear", allow.waitForExists(10_000))
        allow.click()
        val folder = withTimeout(10_000) { announcements.receive() }
        assertEquals("Documents", folder.name)
        composeTestRule.mainClock.advanceTimeByFrame()
        composeTestRule.onNodeWithText("Shared: Documents").assertExists()

        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val grant = machine.state.value.grants.single()
        val documentTree = requireNotNull(androidx.documentfile.provider.DocumentFile.fromTreeUri(
            context, android.net.Uri.parse(grant.treeUri)
        ))
        val storageFixture = requireNotNull(documentTree.createDirectory("storage-${UUID.randomUUID()}"))
        try {
            DirectoryConversationStore.withContentResolver(context.contentResolver)
            val conversation = ConversationRecord(
                id = "fixture", userId = "test-user", provider = "vertex-gemini",
                createdAt = 1, updatedAt = 2,
                messages = listOf(ConversationMessage(role = "user", text = "Plan the next trip"))
            )
            val store = DirectoryConversationStore(storageFixture)
            store.save(conversation)
            val restored = store.list("test-user").single()
            assertEquals("Plan the next trip", restored.title)
            assertEquals(conversation.messages, restored.messages)
            val transcript = requireNotNull(storageFixture.findFile("AgentPlease")
                ?.findFile("conversations")?.listFiles()?.single()
                ?.findFile(".agent-please")?.findFile("conversation.jsonl"))
            requireNotNull(context.contentResolver.openOutputStream(transcript.uri, "wt"))
                .bufferedWriter().use {
                    it.write("""
                        {
                            "role": "user",
                            "text": "Plan the next trip"
                        }
                    """.trimIndent())
                }
            val changedTitle = conversation.copy(updatedAt = 3,
                messages = listOf(ConversationMessage("user", "A different title")))
            assertEquals("artifacts/notes.txt", store.writeArtifact(changedTitle, "notes.txt", "✓\n"))
            assertTrue(runCatching { store.writeArtifact(conversation, "notes.txt", "overwrite") }.isFailure)
            val conversationDirectory = requireNotNull(storageFixture.findFile("AgentPlease")
                ?.findFile("conversations")?.listFiles()?.single())
            val artifact = requireNotNull(conversationDirectory.findFile("artifacts")?.findFile("notes.txt"))
            assertEquals("✓\n", context.contentResolver.openInputStream(artifact.uri)?.bufferedReader()?.use { it.readText() })
            assertEquals(conversation.messages, store.list("test-user").single().messages)
            val update = ConversationStorageMachine.ArtifactOperation.Update
            assertTrue(runCatching { store.writeArtifact(conversation, "missing.txt", "no", update) }.isFailure)
            assertTrue(runCatching { store.writeArtifact(conversation.copy(id = "other"), "notes.txt", "no", update) }.isFailure)
            assertTrue(runCatching { store.writeArtifact(conversation.copy(userId = "other"), "notes.txt", "no", update) }.isFailure)
            assertTrue(runCatching { store.writeArtifact(conversation, "../notes.txt", "no", update) }.isFailure)
            assertEquals("✓\n", context.contentResolver.openInputStream(artifact.uri)?.bufferedReader()?.use { it.readText() })
            assertEquals("artifacts/notes.txt", store.writeArtifact(changedTitle, "notes.txt", "é", update))
            assertEquals("é", context.contentResolver.openInputStream(artifact.uri)?.bufferedReader()?.use { it.readText() })
            assertEquals(listOf("notes.txt"), conversationDirectory.findFile("artifacts")?.listFiles()?.map { it.name })
            val transcriptWithActivity = changedTitle.copy(messages = changedTitle.messages +
                ConversationMessage("tool", "Update artifact — Succeeded"))
            store.save(transcriptWithActivity)
            assertEquals(transcriptWithActivity.messages, store.list("test-user").single().messages)
            assertTrue(artifact.exists())
        } finally {
            assertTrue(storageFixture.delete())
        }

        for ((tool, path, expectedStatus) in listOf(
            Triple("read_file", fixtureName, "error"),
            Triple("write_file", fixtureName, "ok"),
            Triple("list_files", "", "ok"),
            Triple("read_file", fixtureName, "ok"),
            Triple("delete_path", fixtureName, "ok")
        )) {
            composeTestRule.runOnIdle {
                machine.send(FolderSharingMachine.Event.ToolCallReceived(LiveToolCall(
                    name = tool,
                    callId = tool,
                    argumentsJson = """{"shareId":"${folder.id}","path":"$path","content":"simulator fixture"}"""
                )))
            }
            val response = withTimeout(10_000) { responses.receive() }
            assertEquals(tool, response.callId)
            val payload = Json.parseToJsonElement(response.responseJson).jsonObject
            assertEquals(response.responseJson, JsonPrimitive(expectedStatus), payload["status"])
            if (tool == "list_files") assertTrue(response.responseJson.contains(fixtureName))
            if (tool == "read_file" && expectedStatus == "ok") {
                assertEquals(JsonPrimitive("simulator fixture"), payload["content"])
            }
        }
        composeTestRule.runOnIdle {
            machine.send(FolderSharingMachine.Event.ConversationEnded)
            machine.send(FolderSharingMachine.Event.ToolCallReceived(LiveToolCall(
                name = "list_files",
                callId = "after-end",
                argumentsJson = """{"shareId":"${folder.id}"}"""
            )))
        }
        val afterEnd = withTimeout(10_000) { responses.receive() }
        assertEquals(JsonPrimitive("error"), Json.parseToJsonElement(afterEnd.responseJson).jsonObject["status"])
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun endedTranscriptFillsSpaceAboveActions() {
        composeTestRule.setContent {
            AgentPleaseTheme {
                LiveConversationScreen(
                    state = LiveConversationMachine.State.Ended(
                        reason = null,
                        conversation = LiveConversationMachine.State.Conversation(
                            session = LiveSessionResponse(
                                sessionId = "test-session",
                                provider = LiveProvider.vertexMinusGemini,
                                transport = LiveTransport(
                                    actualInstance = LiveRelayWebSocketTransport(
                                        type = GeneratedLiveRelayWebSocketTransport.Type
                                            .relayPeriodWebsocket,
                                        url = "wss://example.invalid/live"
                                    )
                                )
                            ),
                            transcript = listOf(
                                LiveConversationMachine.TranscriptEntry(
                                    LiveConversationMachine.TranscriptRole.User,
                                    "Hello"
                                )
                            )
                        )
                    ),
                    onEvent = {},
                    onBack = {}
                )
            }
        }

        val transcriptBounds = composeTestRule
            .onNode(hasScrollToIndexAction())
            .getBoundsInRoot()
        val actionBounds = composeTestRule
            .onNodeWithContentDescription("Continue conversation")
            .getBoundsInRoot()
        val actionGap = actionBounds.top.value - transcriptBounds.bottom.value

        assertTrue("Expected only padding above Again; got $actionGap dp", actionGap in 0f..24f)
    }

    @Test
    fun endedActionsStayNearTheBottomForShortConversations() {
        composeTestRule.setContent {
            AgentPleaseTheme {
                LiveConversationScreen(
                    state = LiveConversationMachine.State.Ended(
                        reason = null
                    ),
                    onEvent = {},
                    onBack = {}
                )
            }
        }

        val actionBottom =
            composeTestRule
                .onNodeWithText("Continue")
                .getBoundsInRoot()
                .bottom
        val rootBottom =
            composeTestRule
                .onRoot()
                .getBoundsInRoot()
                .bottom

        assertTrue(
            "Again should be near the bottom, but was at $actionBottom in $rootBottom",
            actionBottom.value > rootBottom.value - 120f
        )
    }
}