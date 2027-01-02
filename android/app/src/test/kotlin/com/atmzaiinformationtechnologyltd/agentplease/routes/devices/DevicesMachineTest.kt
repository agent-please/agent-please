package com.atmzaiinformationtechnologyltd.agentplease.routes.devices

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DevicesMachineTest {
    private val mac = DaemonDevice(
        id = "mac-1",
        role = DaemonDeviceRole.Desktop,
        name = "Studio Mac"
    )

    private fun eventFrame(
        sequence: Long,
        event: kotlinx.serialization.json.JsonObject
    ): String =
        buildJsonObject {
            put("type", "agent.event")
            put(
                "from",
                buildJsonObject {
                    put("id", mac.id)
                    put("role", "desktop")
                    put("name", mac.name)
                }
            )
            put(
                "payload",
                buildJsonObject {
                    put("version", 1)
                    put("sequence", sequence)
                    put("occurred_at_ms", 1234)
                    put("event", event)
                }
            )
        }.toString()

    @Test
    fun presenceOnlyListsDesktopDaemons() {
        val frame = buildJsonObject {
            put("type", "presence")
            put(
                "devices",
                kotlinx.serialization.json.buildJsonArray {
                    add(
                        buildJsonObject {
                            put("id", "phone")
                            put("role", "controller")
                            put("name", "Pixel")
                        }
                    )
                    add(
                        buildJsonObject {
                            put("id", "mac-1")
                            put("role", "desktop")
                            put("name", "Studio Mac")
                        }
                    )
                }
            )
        }.toString()

        val transition = DevicesMachine.transition(
            from = DevicesMachine.State.Connected("user-1", emptyList()),
            on = DevicesMachine.Event.FrameReceived(frame)
        )

        assertEquals(
            DevicesMachine.State.Connected("user-1", listOf(mac)),
            transition.state
        )
    }

    @Test
    fun connectingSubscribesListsConversationsAndPingsTheSelectedDaemon() {
        val transition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(device = mac),
            on = RemoteDeviceMachine.Event.SocketOpened
        )

        val effect = transition.effect
            as RemoteDeviceMachine.Effect.Send
        assertEquals(3, effect.commands.size)
        assertEquals(
            DaemonCommand.Subscribe(afterSequence = 0),
            effect.commands[0].command
        )
        assertEquals(
            DaemonCommand.ConversationList,
            effect.commands[1].command
        )
        assertEquals(DaemonCommand.Ping, effect.commands[2].command)
    }

    @Test
    fun conversationListSelectsAndLoadsTheFirstConversation() {
        val frame = eventFrame(
            sequence = 1,
            event = buildJsonObject {
                put(
                    "conversation_list",
                    buildJsonObject {
                        put(
                            "conversations",
                            kotlinx.serialization.json.buildJsonArray {
                                add(
                                    buildJsonObject {
                                        put("conversation_id", "conversation-1")
                                        put("title", "Check the deployment")
                                        put("created_at_ms", 1000)
                                        put("updated_at_ms", 2000)
                                        put("message_count", 2)
                                        put("active_task_id", JsonNull)
                                    }
                                )
                            }
                        )
                    }
                )
            }
        )

        val transition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(
                device = mac,
                phase = RemoteDeviceMachine.Phase.Connected
            ),
            on = RemoteDeviceMachine.Event.FrameReceived(frame)
        )

        assertTrue(transition.state.conversationsLoaded)
        assertEquals(
            "conversation-1",
            transition.state.selectedConversationId
        )
        val effect = transition.effect
            as RemoteDeviceMachine.Effect.Send
        assertEquals(
            DaemonCommand.ConversationLoad("conversation-1"),
            effect.commands.single().command
        )
    }

    @Test
    fun conversationSendStartsANewConversationAndContinuesAnExistingOne() {
        val newConversation = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(
                device = mac,
                phase = RemoteDeviceMachine.Phase.Connected,
                composer = "  Plan the release  "
            ),
            on = RemoteDeviceMachine.Event.ConversationSendRequested
        )
        val startEffect = newConversation.effect
            as RemoteDeviceMachine.Effect.Send
        val startCommand = startEffect.commands.single().command
            as DaemonCommand.ConversationStart
        assertEquals("Plan the release", startCommand.text)
        assertEquals(
            newConversation.state.selectedConversationId,
            startCommand.conversationId
        )
        assertEquals("", newConversation.state.composer)

        val followUp = RemoteDeviceMachine.transition(
            from = newConversation.state.copy(
                composer = "What changed?"
            ),
            on = RemoteDeviceMachine.Event.ConversationSendRequested
        )
        val sendEffect = followUp.effect
            as RemoteDeviceMachine.Effect.Send
        assertEquals(
            DaemonCommand.ConversationSend(
                conversationId = startCommand.conversationId,
                text = "What changed?"
            ),
            sendEffect.commands.single().command
        )
    }

    @Test
    fun taskSnapshotSelectsTheTaskAndConnectsTheSession() {
        val frame = buildJsonObject {
            put("type", "agent.event")
            put(
                "from",
                buildJsonObject {
                    put("id", mac.id)
                    put("role", "desktop")
                    put("name", mac.name)
                }
            )
            put(
                "payload",
                buildJsonObject {
                    put("version", 1)
                    put("sequence", 1)
                    put("task_id", "task-1")
                    put("occurred_at_ms", 1234)
                    put(
                        "event",
                        buildJsonObject {
                            put(
                                "task_snapshot",
                                buildJsonObject {
                                    put("task_id", "task-1")
                                    put("goal", "Check the deployment")
                                    put("state", "running")
                                    put("provider", "amazon-ergo")
                                    put("step_count", 2)
                                    put("tool_count", 6)
                                }
                            )
                        }
                    )
                }
            )
        }.toString()

        val transition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(device = mac),
            on = RemoteDeviceMachine.Event.FrameReceived(frame)
        )

        assertEquals(RemoteDeviceMachine.Phase.Connected, transition.state.phase)
        assertEquals("task-1", transition.state.selectedTaskId)
        assertEquals(
            "Check the deployment",
            transition.state.snapshots["task-1"]?.goal
        )
        assertEquals(2, transition.state.snapshots["task-1"]?.stepCount)
    }

    @Test
    fun startingATaskTargetsTheSelectedDaemon() {
        val transition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(
                device = mac,
                phase = RemoteDeviceMachine.Phase.Connected
            ),
            on = RemoteDeviceMachine.Event.TaskStartRequested(
                "  Check the deployment  "
            )
        )

        val effect = transition.effect
            as RemoteDeviceMachine.Effect.Send
        val command = effect.commands.single()
        assertEquals(transition.state.selectedTaskId, command.taskId)
        assertEquals(
            DaemonCommand.TaskStart("Check the deployment"),
            command.command
        )
    }

    @Test
    fun taskOutputBecomesVisibleActivity() {
        val frame = buildJsonObject {
            put("type", "agent.event")
            put(
                "from",
                buildJsonObject {
                    put("id", mac.id)
                    put("role", "desktop")
                    put("name", mac.name)
                }
            )
            put(
                "payload",
                buildJsonObject {
                    put("version", 1)
                    put("sequence", 9)
                    put("task_id", "task-1")
                    put("occurred_at_ms", 1234)
                    put(
                        "event",
                        buildJsonObject {
                            put(
                                "task_output",
                                buildJsonObject {
                                    put("text", "Build succeeded")
                                }
                            )
                        }
                    )
                }
            )
        }.toString()

        val transition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(
                device = mac,
                phase = RemoteDeviceMachine.Phase.Connected
            ),
            on = RemoteDeviceMachine.Event.FrameReceived(frame)
        )

        assertEquals("Build succeeded", transition.state.activities.last().text)
        assertEquals(false, transition.state.activities.last().isError)
    }

    @Test
    fun updateEventsAndInstallCommandsMatchTheDaemonProtocol() {
        val update = DaemonUpdate(
            version = "1.4.0",
            tag = "daemon-v80",
            releaseUrl = "https://github.com/example/releases/tag/daemon-v80"
        )
        val availableTransition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(
                device = mac,
                phase = RemoteDeviceMachine.Phase.Connected
            ),
            on = RemoteDeviceMachine.Event.FrameReceived(
                eventFrame(
                    sequence = 10,
                    event = buildJsonObject {
                        put(
                            "update_available",
                            buildJsonObject {
                                put("version", update.version)
                                put("tag", update.tag)
                                put("release_url", update.releaseUrl)
                            }
                        )
                    }
                )
            )
        )
        assertEquals(update, availableTransition.state.availableUpdate)
        assertEquals(
            DaemonUpdateStatus.Idle,
            availableTransition.state.updateStatus
        )

        val installTransition = RemoteDeviceMachine.transition(
            from = availableTransition.state,
            on = RemoteDeviceMachine.Event.UpdateInstallRequested
        )
        assertEquals(
            DaemonUpdateStatus.Installing,
            installTransition.state.updateStatus
        )
        val effect = installTransition.effect
            as RemoteDeviceMachine.Effect.Send
        assertEquals(
            DaemonCommand.UpdateInstall(update.tag),
            effect.commands.single().command
        )

        val installedTransition = RemoteDeviceMachine.transition(
            from = installTransition.state,
            on = RemoteDeviceMachine.Event.FrameReceived(
                eventFrame(
                    sequence = 11,
                    event = buildJsonObject {
                        put(
                            "update_installed",
                            buildJsonObject { put("version", update.version) }
                        )
                    }
                )
            )
        )
        assertEquals(
            DaemonUpdateStatus.Installed,
            installedTransition.state.updateStatus
        )

        val retryTransition = RemoteDeviceMachine.transition(
            from = installedTransition.state,
            on = RemoteDeviceMachine.Event.RetryRequested
        )
        assertEquals(null, retryTransition.state.availableUpdate)
        assertEquals(
            DaemonUpdateStatus.Idle,
            retryTransition.state.updateStatus
        )
        assertEquals(null, retryTransition.state.lastSequence)

        val failedTransition = RemoteDeviceMachine.transition(
            from = installedTransition.state,
            on = RemoteDeviceMachine.Event.FrameReceived(
                eventFrame(
                    sequence = 12,
                    event = buildJsonObject {
                        put(
                            "update_failed",
                            buildJsonObject {
                                put("message", "Checksum verification failed.")
                            }
                        )
                    }
                )
            )
        )
        assertEquals(
            DaemonUpdateStatus.Failed,
            failedTransition.state.updateStatus
        )
        assertEquals(
            "Checksum verification failed.",
            failedTransition.state.updateError
        )

        val encoded = DaemonProtocol.encodeCommand(
            DaemonCommandEnvelope(
                commandId = "command-2",
                issuedAtMs = 1234,
                command = DaemonCommand.UpdateInstall(update.tag)
            )
        )
        val command = Json.parseToJsonElement(encoded)
            .jsonObject
            .getValue("command")
            .jsonObject
            .getValue("update_install")
            .jsonObject
        assertEquals(update.tag, command.getValue("tag").jsonPrimitive.content)
    }

    @Test
    fun commandEncodingMatchesTheDaemonProtocol() {
        val encoded = DaemonProtocol.encodeCommand(
            DaemonCommandEnvelope(
                commandId = "command-1",
                taskId = "task-1",
                issuedAtMs = 1234,
                command = DaemonCommand.TaskStart("Check the deployment")
            )
        )
        val value = Json.parseToJsonElement(encoded).jsonObject

        assertEquals("1", value.getValue("version").jsonPrimitive.content)
        assertEquals(
            "command-1",
            value.getValue("command_id").jsonPrimitive.content
        )
        assertEquals("task-1", value.getValue("task_id").jsonPrimitive.content)
        assertEquals(
            "1234",
            value.getValue("issued_at_ms").jsonPrimitive.content
        )
        val command = value.getValue("command").jsonObject
        assertEquals(
            "Check the deployment",
            command.getValue("task_start")
                .jsonObject
                .getValue("goal")
                .jsonPrimitive
                .content
        )
        assertNull(value["extra"])
        assertTrue(command.containsKey("task_start"))
    }
}