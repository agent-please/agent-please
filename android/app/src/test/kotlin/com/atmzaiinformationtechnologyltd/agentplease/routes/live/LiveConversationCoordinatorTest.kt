package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveProvider
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveRelayWebSocketTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveSessionResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.LiveRelayWebSocketTransport as GeneratedLiveRelayWebSocketTransport
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class LiveConversationCoordinatorTest {
    private fun savedConversation(identifier: String) = ConversationRecord(
        id = identifier, userId = "user", provider = "vertex-gemini",
        createdAt = 100, updatedAt = 200,
        messages = listOf(ConversationMessage("user", "Earlier context"))
    )

    @Test
    fun continuingFromHistoryKeepsTheSavedIdentifierAndTranscript() = runTest {
        val saved = savedConversation("original")
        val coordinator = LiveConversationCoordinator(backgroundScope) { user, conversation ->
            LiveConversationMachine(userId = user, savedConversation = conversation, actors = noopActors, scope = backgroundScope)
        }
        val machine = requireNotNull(coordinator.send(LiveConversationCoordinator.Event.Continue("user", saved))).machine
        machine.send(LiveConversationMachine.Event.MicrophonePermissionResult(true))
        val request = machine.state.value as LiveConversationMachine.State.CreatingSession
        assertTrue(request.context.orEmpty().contains("Earlier context"))
        machine.send(LiveConversationMachine.Event.SessionCreated(session()))
        val active = machine.state.value as LiveConversationMachine.State.Connecting
        assertEquals(saved.id, active.conversation.conversationId)
        assertEquals(saved.createdAt, active.conversation.startedAt)
        assertEquals(listOf("Earlier context"), active.conversation.transcript.map { it.text })
    }
    private val noopActors = LiveConversationMachine.Actors(
        requestMicrophonePermission = { awaitCancellation() },
        createSession = { _, _, _ -> awaitCancellation() },
        openTransport = { awaitCancellation() },
        microphoneAudio = { emptyFlow() },
        playAudio = { awaitCancellation() },
        stopAudio = {},
        flushPlayback = {},
        saveConversation = {}
    )

    private fun session() = LiveSessionResponse(
        sessionId = "session-id",
        provider = LiveProvider.vertexMinusGemini,
        transport = LiveTransport(
            actualInstance = LiveRelayWebSocketTransport(
                type = GeneratedLiveRelayWebSocketTransport.Type
                    .relayPeriodWebsocket,
                url = "wss://relay.example/live"
            )
        )
    )

    private fun machine(
        state: LiveConversationMachine.State
    ) = LiveConversationMachine(
        initialState = state,
        actors = noopActors,
        scope = CoroutineScope(StandardTestDispatcher())
    )

    private fun listening(
        conversationId: String
    ): LiveConversationMachine.State = LiveConversationMachine.State.Listening(
        LiveConversationMachine.State.Conversation(
            session = session(),
            conversationId = conversationId
        )
    )

    @Test
    fun restoringTheRouteDoesNotStartTheMicrophone() = runTest {
        val coordinatorScope =
            CoroutineScope(StandardTestDispatcher(testScheduler))
        val coordinator = LiveConversationCoordinator(
            coordinatorScope
        ) { _, _ -> machine(LiveConversationMachine.State.Idle) }

        val presentation =
            coordinator.send(LiveConversationCoordinator.Event.Open("user"))

        assertNotNull(presentation)
        assertEquals(LiveConversationMachine.State.Idle, presentation?.machine?.state?.value)
        assertTrue(
            coordinator.state.value
                is LiveConversationCoordinator.State.Ongoing
        )

        advanceUntilIdle()

        assertTrue(
            coordinator.state.value
                is LiveConversationCoordinator.State.Ongoing
        )
        assertEquals(LiveConversationMachine.State.Idle, presentation?.machine?.state?.value)
    }

    @Test
    fun talkRequestsMicrophoneOnceAndSurfacesDenial() = runTest {
        var permissionRequests = 0
        val coordinator = LiveConversationCoordinator(backgroundScope) { _, _ ->
            LiveConversationMachine(
                actors = noopActors.copy(
                    requestMicrophonePermission = {
                        permissionRequests++
                        false
                    }
                ),
                scope = backgroundScope
            )
        }
        val talk = LiveConversationCoordinator.Event.Open("user", startImmediately = true)
        val machine = requireNotNull(coordinator.send(talk)).machine

        assertEquals(LiveConversationMachine.State.RequestingPermission, machine.state.value)
        assertTrue(coordinator.send(talk)?.machine === machine)

        runCurrent()

        assertEquals(1, permissionRequests)
        assertTrue(machine.state.value is LiveConversationMachine.State.Failed)
        assertEquals(LiveConversationCoordinator.State.Ended(machine), coordinator.state.value)

        val nextMachine = requireNotNull(coordinator.send(talk)).machine
        assertTrue(nextMachine !== machine)
        assertEquals(LiveConversationMachine.State.RequestingPermission, nextMachine.state.value)
    }

    @Test
    fun continuingADifferentConversationEndsTheOngoingOne() = runTest {
        val existing = machine(listening("old"))
        val replacement = machine(LiveConversationMachine.State.Idle)
        val machines = ArrayDeque(listOf(existing, replacement))
        val coordinator = LiveConversationCoordinator(backgroundScope) { _, _ ->
            machines.removeFirst()
        }
        coordinator.send(LiveConversationCoordinator.Event.Open("user"))

        val presentation = coordinator.send(
            LiveConversationCoordinator.Event.Continue(
                userId = "user",
                conversation = savedConversation("new")
            )
        )
        assertEquals(
            LiveConversationMachine.State.RequestingPermission,
            presentation?.machine?.state?.value
        )
        advanceUntilIdle()

        val state = coordinator.state.value
            as LiveConversationCoordinator.State.Ongoing
        assertTrue(state.machine === replacement)
        assertTrue(
            existing.state.value is LiveConversationMachine.State.Ended
        )
    }

    @Test
    fun continuingTheSameConversationReusesItsMachine() = runTest {
        val existing = machine(listening("conversation"))
        val coordinator = LiveConversationCoordinator(backgroundScope) { _, _ ->
            existing
        }
        coordinator.send(LiveConversationCoordinator.Event.Open("user"))

        val presentation = coordinator.send(
            LiveConversationCoordinator.Event.Continue(
                userId = "user",
                conversation = savedConversation("conversation")
            )
        )
        advanceUntilIdle()

        val state = coordinator.state.value
            as LiveConversationCoordinator.State.Ongoing
        assertTrue(state.machine === existing)
        assertTrue(presentation?.machine === existing)
        assertEquals(
            LiveConversationCoordinator.Destination.Conversation("user"),
            presentation?.destination
        )
    }

    @Test
    fun childStateChangesMoveToEnded() = runTest {
        val existing = machine(listening("conversation"))
        val coordinator = LiveConversationCoordinator(backgroundScope) { _, _ ->
            existing
        }
        coordinator.send(LiveConversationCoordinator.Event.Open("user"))

        coordinator.send(
            LiveConversationCoordinator.Event.MachineStateChanged(
                existing,
                LiveConversationMachine.State.Ended("Done", null)
            )
        )
        advanceUntilIdle()

        assertTrue(
            coordinator.state.value
                is LiveConversationCoordinator.State.Ended
        )
        assertNull(coordinator.ongoingConversationID)

        coordinator.send(LiveConversationCoordinator.Event.Dismissed)
        assertEquals(
            LiveConversationCoordinator.State.Idle,
            coordinator.state.value
        )
    }
}