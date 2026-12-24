package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import kotlinx.coroutines.ExperimentalCoroutinesApi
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
        val uri = "content://tree/project"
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
                requestPermission = { true }
            )
        )

        machine.send(
            ConversationStorageMachine.Event.WorkingDirectorySelected(uri)
        )
        advanceUntilIdle()

        assertTrue(
            machine.state.value.state
                is ConversationStorageMachine.State.WorkingDirectory
        )
        assertEquals(1, target.exportAll().size)
        assertTrue(source.exportAll().isEmpty())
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
    fun folderSharingForgetsGrantsWhenConversationEnds() = runTest {
        val machine = FolderSharingMachine(
            scope = this,
            actors = FolderSharingMachine.Actors(
                pickFolder = { "content://tree/project" },
                persistGrant = { true },
                executeTool = { _, _ ->
                    kotlinx.serialization.json.buildJsonObject {
                        put(
                            "status",
                            kotlinx.serialization.json.JsonPrimitive("ok")
                        )
                    }
                }
            ),
            onToolResponse = {}
        )

        machine.send(FolderSharingMachine.Event.ShareRequested)
        advanceUntilIdle()
        assertEquals(1, machine.state.value.grants.size)

        machine.send(FolderSharingMachine.Event.ConversationEnded)
        assertTrue(machine.state.value.grants.isEmpty())
    }
}
