package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ConversationStorageMachineTest {
    private class MemoryStore(
        private var conversations: List<ConversationRecord> = emptyList()
    ) : ConversationStore {
        override fun list(userId: String): List<ConversationRecord> =
            conversations.filter { it.userId == userId }

        override fun save(conversation: ConversationRecord) {
            conversations = conversations.filterNot {
                it.userId == conversation.userId &&
                    it.id == conversation.id
            } + conversation
        }

        override fun delete(userId: String, conversationId: String) {
            conversations = conversations.filterNot {
                it.userId == userId && it.id == conversationId
            }
        }

        override fun deleteAllForUser(userId: String) {
            conversations = conversations.filterNot {
                it.userId == userId
            }
        }

        override fun exportAll(): List<ConversationRecord> = conversations

        override fun replaceAll(
            conversations: List<ConversationRecord>
        ) {
            this.conversations = conversations
        }
    }

    private fun conversation(id: String) = ConversationRecord(
        id = id,
        userId = "user-id",
        provider = "vertex-gemini",
        createdAt = 1,
        updatedAt = 2,
        messages = listOf(
            ConversationMessage(role = "user", text = "Hello")
        )
    )

    @Test
    fun restoreDefaultsToManagedStorage() = runTest {
        val machine = ConversationStorageMachine(
            scope = this,
            actors = ConversationStorageMachine.Actors(
                loadLocation = { null },
                saveLocation = {},
                loadWorkingDirectory = { "content://tree/project" },
                saveWorkingDirectory = {},
                clearWorkingDirectory = {},
                createManagedStore = { MemoryStore() },
                createDirectoryStore = { MemoryStore() },
                readWorkingDirectoryName = { null },
                requestPermission = { false }
            )
        )

        machine.send(ConversationStorageMachine.Event.Appeared)
        advanceUntilIdle()

        assertEquals(
            ConversationStorageMachine.State.Managed,
            machine.state.value.state
        )
    }

    @Test
    fun migratesManagedConversationsIntoWorkingDirectory() = runTest {
        val source = MemoryStore(listOf(conversation("one")))
        val target = MemoryStore()
        val uri = "content://provider/tree/primary%3Aagent-p"
        val machine = ConversationStorageMachine(
            scope = this,
            actors = ConversationStorageMachine.Actors(
                loadLocation = { null },
                saveLocation = {},
                loadWorkingDirectory = { uri },
                saveWorkingDirectory = {},
                clearWorkingDirectory = {},
                createManagedStore = { source },
                createDirectoryStore = { target },
                readWorkingDirectoryName = { "agent-p" },
                requestPermission = { true }
            )
        )

        machine.send(
            ConversationStorageMachine.Event.WorkingDirectorySelected(uri)
        )
        advanceUntilIdle()

        assertEquals(
            ConversationStorageMachine.State.WorkingDirectory("agent-p"),
            machine.state.value.state
        )
        assertEquals(1, target.exportAll().size)
        assertTrue(source.exportAll().isEmpty())
    }

    @Test
    fun restoringAnExistingGrantReplacesTheLegacyEncodedLabel() = runTest {
        var savedLocation = ConversationStorageMachine.StorageLocation("primary%3Aagent-p")
        val target = MemoryStore()
        val machine = ConversationStorageMachine(
            scope = this,
            actors = ConversationStorageMachine.Actors(
                loadLocation = { savedLocation },
                saveLocation = { savedLocation = requireNotNull(it) },
                loadWorkingDirectory = { "content://provider/tree/primary%3Aagent-p" },
                saveWorkingDirectory = {},
                clearWorkingDirectory = {},
                createManagedStore = { MemoryStore() },
                createDirectoryStore = { target },
                readWorkingDirectoryName = { "agent-p" },
                requestPermission = { true }
            )
        )

        machine.send(ConversationStorageMachine.Event.Appeared)
        advanceUntilIdle()

        assertEquals(ConversationStorageMachine.State.WorkingDirectory("agent-p"), machine.state.value.state)
        assertEquals("agent-p", savedLocation.name)
        assertEquals(target, machine.state.value.activeStore)
    }

    @Test
    fun permissionLossDoesNotExposeManagedStorage() = runTest {
        val machine = ConversationStorageMachine(
            scope = this,
            actors = ConversationStorageMachine.Actors(
                loadLocation = {
                    ConversationStorageMachine.StorageLocation("Project")
                },
                saveLocation = {},
                loadWorkingDirectory = { "content://tree/project" },
                saveWorkingDirectory = {},
                clearWorkingDirectory = {},
                createManagedStore = { MemoryStore() },
                createDirectoryStore = { MemoryStore() },
                readWorkingDirectoryName = { "Project" },
                requestPermission = { false }
            )
        )

        machine.send(ConversationStorageMachine.Event.Appeared)
        advanceUntilIdle()

        assertTrue(
            machine.state.value.state
                is ConversationStorageMachine.State.PermissionRequired
        )
        assertNull(machine.state.value.activeStore)
    }

    @Test
    fun artifactResumesOnlyAfterWorkingFolderMigration() = runTest {
        val source = MemoryStore(listOf(conversation("one")))
        val target = MemoryStore()
        val migration = CompletableDeferred<Unit>()
        val responses = mutableListOf<LiveToolResponse>()
        val operations = mutableListOf<ConversationStorageMachine.ArtifactOperation>()
        val machine = ConversationStorageMachine(this, ConversationStorageMachine.Actors(
            loadLocation = { null },
            saveLocation = { migration.await() },
            loadWorkingDirectory = { null },
            saveWorkingDirectory = {},
            clearWorkingDirectory = {},
            createManagedStore = { source },
            createDirectoryStore = { target },
            readWorkingDirectoryName = { "Project" },
            requestPermission = { true },
            writeArtifact = { store, record, filename, content, operation ->
                operations.add(operation)
                assertEquals(target, store)
                assertEquals(conversation("one"), record)
                assertEquals("notes.md", filename)
                assertEquals("✓\n", content)
                "artifacts/$filename"
            }
        ))
        machine.send(ConversationStorageMachine.Event.Appeared)
        advanceUntilIdle()
        assertEquals(ConversationStorageMachine.ArtifactState.Idle, machine.state.value.artifact)
        machine.send(ConversationStorageMachine.Event.ArtifactRequested(
            LiveToolCall("save_artifact", "call-1", "content-1", """{"filename":"notes.md","content":"✓\n"}"""),
            conversation("one"), { responses.add(it) }
        ))
        assertEquals(false, (machine.state.value.artifact as ConversationStorageMachine.ArtifactState.NeedsFolder).reconnect)
        machine.send(ConversationStorageMachine.Event.ArtifactPickerRequested)
        machine.send(ConversationStorageMachine.Event.ArtifactFolderSelected("content://provider/tree/project"))
        advanceUntilIdle()
        assertTrue(responses.isEmpty())
        migration.complete(Unit)
        advanceUntilIdle()
        assertEquals(LiveToolResponse("save_artifact", "call-1", "content-1",
            """{"status":"saved","path":"artifacts/notes.md"}"""), responses.single())
        assertEquals(ConversationStorageMachine.ArtifactState.Idle, machine.state.value.artifact)
        machine.send(ConversationStorageMachine.Event.ArtifactRequested(
            LiveToolCall("update_artifact", "call-2", argumentsJson = """{"filename":"notes.md","content":"✓\n"}"""),
            conversation("one"), { responses.add(it) }
        ))
        advanceUntilIdle()
        assertEquals(listOf(ConversationStorageMachine.ArtifactOperation.Create, ConversationStorageMachine.ArtifactOperation.Update), operations)
        assertEquals(LiveToolResponse("update_artifact", "call-2", responseJson =
            """{"status":"updated","path":"artifacts/notes.md"}"""), responses.last())
    }

    @Test
    fun artifactRejectsPathsAndNonStringContentWithoutPrompting() = runTest {
        val machine = ConversationStorageMachine(this, ConversationStorageMachine.Actors(
            loadLocation = { null }, saveLocation = {}, loadWorkingDirectory = { null },
            saveWorkingDirectory = {}, clearWorkingDirectory = {}, createManagedStore = { MemoryStore() },
            createDirectoryStore = { error("No directory should be opened") },
            readWorkingDirectoryName = { null }, requestPermission = { error("No permission should be requested") },
            writeArtifact = { _, _, _, _, _ -> error("Invalid calls must not write") }
        ), ConversationStorageMachine.State.Managed)
        val responses = mutableListOf<LiveToolResponse>()
        for (tool in listOf("save_artifact", "update_artifact")) for (arguments in listOf(
            """{"filename":"../escape.md","content":"x"}""",
            """{"filename":"nested\\file.md","content":"x"}""",
            """{"filename":"/escape.md","content":"x"}""",
            """{"filename":"..","content":"x"}""",
            """{"filename":"file.md","content":42}"""
        )) {
            machine.send(ConversationStorageMachine.Event.ArtifactRequested(
                LiveToolCall(tool, arguments, argumentsJson = arguments), conversation("one"), { responses.add(it) }
            ))
        }
        assertEquals(10, responses.size)
        assertTrue(responses.all { it.responseJson.contains(""""status":"error"""") })
        assertEquals(ConversationStorageMachine.ArtifactState.Idle, machine.state.value.artifact)
    }

    @Test
    fun lostGrantCanBeDeclinedAndEndedConversationIgnoresLatePickerResult() = runTest {
        val target = MemoryStore()
        val responses = mutableListOf<LiveToolResponse>()
        val machine = ConversationStorageMachine(this, ConversationStorageMachine.Actors(
            loadLocation = { ConversationStorageMachine.StorageLocation("Project") },
            saveLocation = {}, loadWorkingDirectory = { "content://provider/tree/prior" },
            saveWorkingDirectory = { error("A stale picker must not select a folder") }, clearWorkingDirectory = {},
            createManagedStore = { MemoryStore() }, createDirectoryStore = { target },
            readWorkingDirectoryName = { "Project" }, requestPermission = { true },
            writeArtifact = { _, _, _, _, operation ->
                assertEquals(ConversationStorageMachine.ArtifactOperation.Update, operation)
                throw SecurityException("Revoked")
            }
        ))
        machine.send(ConversationStorageMachine.Event.Appeared)
        advanceUntilIdle()
        for (identifier in listOf("decline", "end")) {
            machine.send(ConversationStorageMachine.Event.ArtifactRequested(
                LiveToolCall("update_artifact", identifier, argumentsJson = """{"filename":"notes.md","content":""}"""),
                conversation(identifier), { responses.add(it) }
            ))
            advanceUntilIdle()
            assertTrue((machine.state.value.artifact as ConversationStorageMachine.ArtifactState.NeedsFolder).reconnect)
            if (identifier == "decline") {
                machine.send(ConversationStorageMachine.Event.ArtifactDeclined)
            } else {
                machine.send(ConversationStorageMachine.Event.ArtifactPickerRequested)
                machine.send(ConversationStorageMachine.Event.ArtifactConversationEnded(identifier))
                machine.send(ConversationStorageMachine.Event.ArtifactFolderSelected("content://provider/tree/late"))
            }
            assertEquals(ConversationStorageMachine.ArtifactState.Idle, machine.state.value.artifact)
        }
        advanceUntilIdle()
        assertEquals(LiveToolResponse("update_artifact", "decline", responseJson = """{"status":"cancelled"}"""), responses.single())
    }

    @Test
    fun folderSharingForgetsGrantsWhenConversationEnds() = runTest {
        val announcements = mutableListOf<FolderSharingMachine.SharedFolder>()
        val machine = FolderSharingMachine(
            scope = this,
            actors = FolderSharingMachine.Actors(
                readGrantedFolderName = { "Screenshots" },
                executeTool = { _, _ ->
                    kotlinx.serialization.json.buildJsonObject {
                        put(
                            "status",
                            kotlinx.serialization.json.JsonPrimitive("ok")
                        )
                    }
                }
            ),
            onToolResponse = {},
            onFolderShared = { announcements.add(it) }
        )

        machine.send(FolderSharingMachine.Event.FolderPicked(
            "content://provider/tree/primary%3APictures%2FScreenshots"
        ))
        advanceUntilIdle()
        assertEquals(1, machine.state.value.grants.size)
        assertEquals("Screenshots", announcements.single().name)
        assertEquals(machine.state.value.grants.single().folder.id, announcements.single().id)

        machine.send(FolderSharingMachine.Event.ConversationEnded)
        assertTrue(machine.state.value.grants.isEmpty())
    }
}
