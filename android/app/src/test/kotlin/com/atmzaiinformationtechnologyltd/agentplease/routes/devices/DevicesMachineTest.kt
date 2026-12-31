package com.atmzaiinformationtechnologyltd.agentplease.routes.devices

import kotlinx.serialization.json.Json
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
    fun connectingSubscribesAndPingsTheSelectedDaemon() {
        val transition = RemoteDeviceMachine.transition(
            from = RemoteDeviceMachine.State(device = mac),
            on = RemoteDeviceMachine.Event.SocketOpened
        )

        val effect = transition.effect
            as RemoteDeviceMachine.Effect.Send
        assertEquals(2, effect.commands.size)
        assertEquals(
            DaemonCommand.Subscribe(afterSequence = 0),
            effect.commands[0].command
        )
        assertEquals(DaemonCommand.Ping, effect.commands[1].command)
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