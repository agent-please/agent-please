package com.atmzaiinformationtechnologyltd.agentplease.routes.devices

import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.HttpUrl.Companion.toHttpUrl

@Serializable
enum class DaemonDeviceRole {
    @SerialName("desktop")
    Desktop,

    @SerialName("controller")
    Controller
}

@Serializable
data class DaemonDevice(
    val id: String,
    val role: DaemonDeviceRole,
    val name: String,
    val hostname: String? = null
)

@Serializable
enum class DaemonTaskState {
    @SerialName("queued")
    Queued,

    @SerialName("preparing")
    Preparing,

    @SerialName("running")
    Running,

    @SerialName("stopping")
    Stopping,

    @SerialName("stopped")
    Stopped,

    @SerialName("succeeded")
    Succeeded,

    @SerialName("failed")
    Failed;

    val isTerminal: Boolean
        get() = this == Stopped || this == Succeeded || this == Failed
}

@Serializable
data class DaemonTaskSnapshot(
    @SerialName("task_id") val taskId: String,
    val goal: String,
    val state: DaemonTaskState,
    val provider: String? = null,
    @SerialName("step_count") val stepCount: Int = 0,
    @SerialName("tool_count") val toolCount: Int = 0,
    val message: String? = null
)

data class DaemonUpdate(
    val version: String,
    val tag: String,
    val releaseUrl: String
)

enum class DaemonUpdateStatus {
    Idle,
    Installing,
    Installed,
    Failed
}

sealed interface DaemonEvent {
    data class TaskSnapshot(val snapshot: DaemonTaskSnapshot) : DaemonEvent
    data class TaskOutput(val text: String) : DaemonEvent
    data class TaskCompleted(val summary: String) : DaemonEvent
    data class TaskFailed(val message: String) : DaemonEvent
    data object TaskStopped : DaemonEvent
    data class PermissionRequested(
        val requestId: String,
        val title: String,
        val detail: String
    ) : DaemonEvent

    data class ToolStarted(val callId: String, val name: String) : DaemonEvent
    data class ToolCompleted(
        val callId: String,
        val name: String,
        val output: String,
        val isError: Boolean
    ) : DaemonEvent

    data class UpdateAvailable(val update: DaemonUpdate) : DaemonEvent
    data class UpdateInstalling(val version: String) : DaemonEvent
    data class UpdateInstalled(val version: String) : DaemonEvent
    data class UpdateFailed(val message: String) : DaemonEvent

    data class CommandRejected(
        val commandId: String,
        val message: String
    ) : DaemonEvent

    data object Pong : DaemonEvent
}

data class DaemonEventEnvelope(
    val version: Int,
    val sequence: Long,
    val taskId: String?,
    val occurredAtMs: Long,
    val event: DaemonEvent
)

sealed interface DaemonCommand {
    data class Subscribe(val afterSequence: Long?) : DaemonCommand
    data class TaskStart(val goal: String) : DaemonCommand
    data object TaskStop : DaemonCommand
    data class TaskInput(val text: String) : DaemonCommand
    data class PermissionDecision(
        val requestId: String,
        val approved: Boolean
    ) : DaemonCommand

    data class UpdateInstall(val tag: String) : DaemonCommand

    data object Ping : DaemonCommand
}

data class DaemonCommandEnvelope(
    val commandId: String = UUID.randomUUID().toString(),
    val taskId: String? = null,
    val issuedAtMs: Long = System.currentTimeMillis(),
    val command: DaemonCommand,
    val version: Int = 1
)

sealed interface DaemonIncomingFrame {
    data class Presence(val devices: List<DaemonDevice>) : DaemonIncomingFrame
    data class Event(
        val from: DaemonDevice,
        val envelope: DaemonEventEnvelope
    ) : DaemonIncomingFrame

    data class Error(
        val code: String,
        val message: String
    ) : DaemonIncomingFrame
}

object DaemonProtocol {
    private val json = Json { ignoreUnknownKeys = true }

    fun decodeFrame(text: String): DaemonIncomingFrame? {
        val root = runCatching {
            json.parseToJsonElement(text).jsonObject
        }.getOrNull() ?: return null
        return when (root["type"]?.jsonPrimitive?.contentOrNull) {
            "presence" -> {
                val devices = root["devices"]?.let {
                    json.decodeFromJsonElement<List<DaemonDevice>>(it)
                } ?: return null
                DaemonIncomingFrame.Presence(devices)
            }

            "agent.event" -> {
                val from = root["from"]?.let {
                    json.decodeFromJsonElement<DaemonDevice>(it)
                } ?: return null
                val payload = root["payload"]?.jsonObject ?: return null
                val event = payload["event"]?.let(::decodeEvent) ?: return null
                DaemonIncomingFrame.Event(
                    from = from,
                    envelope = DaemonEventEnvelope(
                        version = payload["version"]?.jsonPrimitive?.int ?: 1,
                        sequence = payload["sequence"]?.jsonPrimitive?.long ?: 0,
                        taskId = payload["task_id"]?.jsonPrimitive?.contentOrNull,
                        occurredAtMs = payload["occurred_at_ms"]?.jsonPrimitive?.long ?: 0,
                        event = event
                    )
                )
            }

            "error" -> {
                val error = root["error"]?.jsonObject ?: return null
                DaemonIncomingFrame.Error(
                    code = error["code"]?.jsonPrimitive?.contentOrNull.orEmpty(),
                    message = error["message"]?.jsonPrimitive?.contentOrNull.orEmpty()
                )
            }

            else -> null
        }
    }

    fun encodeCommand(envelope: DaemonCommandEnvelope): String {
        val command = when (val value = envelope.command) {
            is DaemonCommand.Subscribe -> buildJsonObject {
                put(
                    "subscribe",
                    buildJsonObject {
                        put(
                            "after_sequence",
                            value.afterSequence?.let(::JsonPrimitive) ?: JsonNull
                        )
                    }
                )
            }

            is DaemonCommand.TaskStart -> buildJsonObject {
                put(
                    "task_start",
                    buildJsonObject { put("goal", value.goal) }
                )
            }

            DaemonCommand.TaskStop -> JsonPrimitive("task_stop")
            is DaemonCommand.TaskInput -> buildJsonObject {
                put(
                    "task_input",
                    buildJsonObject { put("text", value.text) }
                )
            }

            is DaemonCommand.PermissionDecision -> buildJsonObject {
                put(
                    "permission_decision",
                    buildJsonObject {
                        put("request_id", value.requestId)
                        put("approved", value.approved)
                    }
                )
            }

            is DaemonCommand.UpdateInstall -> buildJsonObject {
                put(
                    "update_install",
                    buildJsonObject { put("tag", value.tag) }
                )
            }

            DaemonCommand.Ping -> JsonPrimitive("ping")
        }
        return buildJsonObject {
            put("version", envelope.version)
            put("command_id", envelope.commandId)
            put(
                "task_id",
                envelope.taskId?.let(::JsonPrimitive) ?: JsonNull
            )
            put("issued_at_ms", envelope.issuedAtMs)
            put("command", command)
        }.toString()
    }

    private fun decodeEvent(element: JsonElement): DaemonEvent? =
        when (element) {
            is JsonPrimitive -> when (element.contentOrNull) {
                "task_stopped" -> DaemonEvent.TaskStopped
                "pong" -> DaemonEvent.Pong
                else -> null
            }

            is JsonObject -> when {
                element["task_snapshot"] != null ->
                    DaemonEvent.TaskSnapshot(
                        json.decodeFromJsonElement(
                            DaemonTaskSnapshot.serializer(),
                            element.getValue("task_snapshot")
                        )
                    )

                element["task_output"] != null ->
                    DaemonEvent.TaskOutput(
                        element.getValue("task_output")
                            .jsonObject
                            .getValue("text")
                            .jsonPrimitive
                            .content
                    )

                element["task_completed"] != null ->
                    DaemonEvent.TaskCompleted(
                        element.getValue("task_completed")
                            .jsonObject
                            .getValue("summary")
                            .jsonPrimitive
                            .content
                    )

                element["task_failed"] != null ->
                    DaemonEvent.TaskFailed(
                        element.getValue("task_failed")
                            .jsonObject
                            .getValue("message")
                            .jsonPrimitive
                            .content
                    )

                element["permission_requested"] != null -> {
                    val permission = element.getValue("permission_requested").jsonObject
                    DaemonEvent.PermissionRequested(
                        requestId = permission.getValue("request_id")
                            .jsonPrimitive
                            .content,
                        title = permission.getValue("title")
                            .jsonPrimitive
                            .content,
                        detail = permission.getValue("detail")
                            .jsonPrimitive
                            .content
                    )
                }

                element["tool_started"] != null -> {
                    val tool = element.getValue("tool_started").jsonObject
                    DaemonEvent.ToolStarted(
                        callId = tool.getValue("call_id").jsonPrimitive.content,
                        name = tool.getValue("name").jsonPrimitive.content
                    )
                }

                element["tool_completed"] != null -> {
                    val tool = element.getValue("tool_completed").jsonObject
                    DaemonEvent.ToolCompleted(
                        callId = tool.getValue("call_id").jsonPrimitive.content,
                        name = tool.getValue("name").jsonPrimitive.content,
                        output = tool.getValue("output").jsonPrimitive.content,
                        isError = tool.getValue("is_error").jsonPrimitive.content
                            .toBooleanStrict()
                    )
                }

                element["update_available"] != null -> {
                    val update = element.getValue("update_available").jsonObject
                    DaemonEvent.UpdateAvailable(
                        DaemonUpdate(
                            version = update.getValue("version")
                                .jsonPrimitive
                                .content,
                            tag = update.getValue("tag")
                                .jsonPrimitive
                                .content,
                            releaseUrl = update.getValue("release_url")
                                .jsonPrimitive
                                .content
                        )
                    )
                }

                element["update_installing"] != null ->
                    DaemonEvent.UpdateInstalling(
                        element.getValue("update_installing")
                            .jsonObject
                            .getValue("version")
                            .jsonPrimitive
                            .content
                    )

                element["update_installed"] != null ->
                    DaemonEvent.UpdateInstalled(
                        element.getValue("update_installed")
                            .jsonObject
                            .getValue("version")
                            .jsonPrimitive
                            .content
                    )

                element["update_failed"] != null ->
                    DaemonEvent.UpdateFailed(
                        element.getValue("update_failed")
                            .jsonObject
                            .getValue("message")
                            .jsonPrimitive
                            .content
                    )

                element["command_rejected"] != null -> {
                    val rejected = element.getValue("command_rejected").jsonObject
                    DaemonEvent.CommandRejected(
                        commandId = rejected.getValue("command_id")
                            .jsonPrimitive
                            .content,
                        message = rejected.getValue("message")
                            .jsonPrimitive
                            .content
                    )
                }

                else -> null
            }

            else -> null
        }
}

interface DeviceSignalingConnection {
    fun send(text: String)
    fun cancel()
}

data class DeviceSignalingActors(
    val open: (
        userId: String,
        controllerId: String,
        controllerName: String,
        onOpen: () -> Unit,
        onFrame: (String) -> Unit,
        onClose: (String?) -> Unit
    ) -> DeviceSignalingConnection
)

fun liveDeviceSignalingActors(
    client: OkHttpClient,
    baseUrl: String = "https://api.agentp.lease"
): DeviceSignalingActors =
    DeviceSignalingActors(
        open = { userId, controllerId, controllerName, onOpen, onFrame, onClose ->
            val url = baseUrl.toHttpUrl().newBuilder()
                .addPathSegment("user")
                .addPathSegment(userId)
                .addPathSegment("signaling")
                .addQueryParameter("role", "controller")
                .addQueryParameter("deviceId", controllerId)
                .addQueryParameter("deviceName", controllerName)
                .build()
            val request = Request.Builder().url(url).build()
            val socket = client.newWebSocket(
                request,
                object : WebSocketListener() {
                    override fun onOpen(
                        webSocket: WebSocket,
                        response: Response
                    ) {
                        onOpen()
                    }

                    override fun onMessage(
                        webSocket: WebSocket,
                        text: String
                    ) {
                        onFrame(text)
                    }

                    override fun onClosing(
                        webSocket: WebSocket,
                        code: Int,
                        reason: String
                    ) {
                        webSocket.close(1000, null)
                    }

                    override fun onClosed(
                        webSocket: WebSocket,
                        code: Int,
                        reason: String
                    ) {
                        onClose(reason.ifEmpty { null })
                    }

                    override fun onFailure(
                        webSocket: WebSocket,
                        t: Throwable,
                        response: Response?
                    ) {
                        onClose(t.message ?: t.toString())
                    }
                }
            )
            object : DeviceSignalingConnection {
                override fun send(text: String) {
                    socket.send(text)
                }

                override fun cancel() {
                    socket.cancel()
                }
            }
        }
    )

class DevicesMachine(
    private val controllerId: String = UUID.randomUUID().toString(),
    private val controllerName: String = "Android",
    private val actors: DeviceSignalingActors,
    private val scope: CoroutineScope,
    initialState: State = State.Idle
) {
    sealed interface State {
        data object Idle : State
        data class Connecting(val userId: String) : State
        data class Connected(
            val userId: String,
            val devices: List<DaemonDevice>
        ) : State

        data class Failed(
            val userId: String,
            val message: String
        ) : State
    }

    sealed interface Event {
        data class StartRequested(val userId: String) : Event
        data object SocketOpened : Event
        data class FrameReceived(val text: String) : Event
        data class SocketClosed(val message: String?) : Event
        data object StopRequested : Event
    }

    sealed interface Effect {
        data class Open(val userId: String) : Effect
        data object Close : Effect
    }

    data class Transition(
        val state: State,
        val effect: Effect? = null
    )

    private val _state = MutableStateFlow(initialState)
    val state: StateFlow<State> = _state.asStateFlow()

    private var connection: DeviceSignalingConnection? = null

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.state
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        when (effect) {
            is Effect.Open -> {
                connection?.cancel()
                connection = actors.open(
                    effect.userId,
                    controllerId,
                    controllerName,
                    { scope.launch { send(Event.SocketOpened) } },
                    { scope.launch { send(Event.FrameReceived(it)) } },
                    { scope.launch { send(Event.SocketClosed(it)) } }
                )
            }

            Effect.Close -> {
                connection?.cancel()
                connection = null
            }
        }
    }

    companion object {
        fun transition(from: State, on: Event): Transition =
            when (on) {
                is Event.StartRequested -> when (from) {
                    State.Idle,
                    is State.Failed -> Transition(
                        State.Connecting(on.userId),
                        Effect.Open(on.userId)
                    )

                    is State.Connecting,
                    is State.Connected -> Transition(from)
                }

                Event.SocketOpened -> when (from) {
                    is State.Connecting,
                    is State.Failed -> {
                        val userId = when (from) {
                            is State.Connecting -> from.userId
                            is State.Failed -> from.userId
                        }
                        Transition(State.Connected(userId, emptyList()))
                    }

                    else -> Transition(from)
                }

                is Event.FrameReceived -> {
                    val frame = DaemonProtocol.decodeFrame(on.text)
                    if ((from is State.Connected ||
                        from is State.Connecting ||
                        from is State.Failed) &&
                        frame is DaemonIncomingFrame.Presence
                    ) {
                        val userId = when (from) {
                            is State.Connected -> from.userId
                            is State.Connecting -> from.userId
                            is State.Failed -> from.userId
                        }
                        val devices = frame.devices
                            .filter { it.role == DaemonDeviceRole.Desktop }
                            .sortedBy { it.name.lowercase() }
                        Transition(State.Connected(userId, devices))
                    } else {
                        Transition(from)
                    }
                }

                is Event.SocketClosed -> when (from) {
                    State.Idle -> Transition(from)
                    is State.Connecting -> Transition(
                        State.Failed(
                            from.userId,
                            on.message ?: "The devices connection closed."
                        )
                    )

                    is State.Connected -> Transition(
                        State.Failed(
                            from.userId,
                            on.message ?: "The devices connection closed."
                        )
                    )

                    is State.Failed -> Transition(from)
                }

                Event.StopRequested -> Transition(
                    State.Idle,
                    Effect.Close
                )
            }
    }
}

data class DaemonActivity(
    val id: String,
    val text: String,
    val isError: Boolean
)

class RemoteDeviceMachine(
    private val device: DaemonDevice,
    private val userId: String,
    private val controllerId: String = UUID.randomUUID().toString(),
    private val controllerName: String = "Android",
    private val actors: DeviceSignalingActors,
    private val scope: CoroutineScope,
    initialState: State? = null
) {
    sealed interface Phase {
        data object Connecting : Phase
        data object Connected : Phase
        data class Failed(val message: String) : Phase
        data object Disconnected : Phase
    }

    data class State(
        val device: DaemonDevice,
        val phase: Phase = Phase.Connecting,
        val snapshots: Map<String, DaemonTaskSnapshot> = emptyMap(),
        val taskOrder: List<String> = emptyList(),
        val selectedTaskId: String? = null,
        val activities: List<DaemonActivity> = emptyList(),
        val lastSequence: Long? = null,
        val availableUpdate: DaemonUpdate? = null,
        val updateStatus: DaemonUpdateStatus = DaemonUpdateStatus.Idle,
        val updateError: String? = null
    )

    sealed interface Event {
        data object StartRequested : Event
        data object SocketOpened : Event
        data class FrameReceived(val text: String) : Event
        data class SocketClosed(val message: String?) : Event
        data class TaskStartRequested(val goal: String) : Event
        data object TaskStopRequested : Event
        data class TaskSelected(val taskId: String) : Event
        data object UpdateInstallRequested : Event
        data object UpdateDismissed : Event
        data object RetryRequested : Event
        data object DisconnectRequested : Event
    }

    sealed interface Effect {
        data object Open : Effect
        data object Close : Effect
        data class Send(val commands: List<DaemonCommandEnvelope>) : Effect
    }

    data class Transition(
        val state: State,
        val effect: Effect? = null
    )

    private val _state = MutableStateFlow(initialState ?: State(device))
    val state: StateFlow<State> = _state.asStateFlow()

    private var connection: DeviceSignalingConnection? = null

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.state
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        when (effect) {
            Effect.Open -> {
                connection?.cancel()
                connection = actors.open(
                    userId,
                    controllerId,
                    controllerName,
                    { scope.launch { send(Event.SocketOpened) } },
                    { scope.launch { send(Event.FrameReceived(it)) } },
                    { scope.launch { send(Event.SocketClosed(it)) } }
                )
            }

            Effect.Close -> {
                connection?.cancel()
                connection = null
            }

            is Effect.Send -> {
                val connection = connection
                if (connection == null) {
                    send(Event.SocketClosed("The device connection is unavailable."))
                    return
                }
                for (command in effect.commands) {
                    connection.send(DaemonProtocol.encodeCommand(command))
                }
            }
        }
    }

    companion object {
        fun transition(from: State, on: Event): Transition =
            when (on) {
                Event.StartRequested -> when (from.phase) {
                    Phase.Disconnected,
                    Phase.Connecting -> Transition(
                        from.copy(phase = Phase.Connecting),
                        Effect.Open
                    )

                    else -> Transition(from)
                }

                Event.SocketOpened -> Transition(
                    from,
                    Effect.Send(
                        listOf(
                            DaemonCommandEnvelope(
                                taskId = null,
                                command = DaemonCommand.Subscribe(
                                    afterSequence = from.lastSequence ?: 0
                                )
                            ),
                            DaemonCommandEnvelope(command = DaemonCommand.Ping)
                        )
                    )
                )

                is Event.FrameReceived -> {
                    when (val frame = DaemonProtocol.decodeFrame(on.text)) {
                        null -> Transition(from)
                        is DaemonIncomingFrame.Presence -> Transition(from)
                        is DaemonIncomingFrame.Error -> Transition(
                            from.copy(phase = Phase.Failed(frame.message))
                        )

                        is DaemonIncomingFrame.Event -> {
                            if (frame.from.id != from.device.id) {
                                Transition(from)
                            } else {
                                var next = from
                                if (next.phase != Phase.Disconnected) {
                                    next = next.copy(phase = Phase.Connected)
                                }
                                if (frame.envelope.sequence >
                                    (next.lastSequence ?: 0)
                                ) {
                                    next = next.copy(
                                        lastSequence = frame.envelope.sequence
                                    )
                                }
                                when (val event = frame.envelope.event) {
                                    is DaemonEvent.TaskSnapshot -> {
                                        val snapshot = event.snapshot
                                        val order = if (
                                            next.snapshots.containsKey(snapshot.taskId)
                                        ) {
                                            next.taskOrder
                                        } else {
                                            next.taskOrder + snapshot.taskId
                                        }
                                        next = next.copy(
                                            snapshots = next.snapshots +
                                                (snapshot.taskId to snapshot),
                                            taskOrder = order,
                                            selectedTaskId =
                                                next.selectedTaskId ?: snapshot.taskId
                                        )
                                    }

                                    is DaemonEvent.TaskOutput -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                event.text,
                                                false
                                            )
                                        )
                                    }

                                    is DaemonEvent.TaskCompleted -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                event.summary,
                                                false
                                            )
                                        )
                                    }

                                    is DaemonEvent.TaskFailed -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                event.message,
                                                true
                                            )
                                        )
                                    }

                                    DaemonEvent.TaskStopped -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                "The task was stopped.",
                                                false
                                            )
                                        )
                                    }

                                    is DaemonEvent.PermissionRequested -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                "${event.title}: ${event.detail}",
                                                false
                                            )
                                        )
                                    }

                                    is DaemonEvent.ToolStarted -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                "Using ${event.name}…",
                                                false
                                            )
                                        )
                                    }

                                    is DaemonEvent.ToolCompleted -> {
                                        val text = event.output.ifEmpty {
                                            if (event.isError) {
                                                "${event.name} failed."
                                            } else {
                                                "${event.name} completed."
                                            }
                                        }
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                text,
                                                event.isError
                                            )
                                        )
                                    }

                                    is DaemonEvent.UpdateAvailable -> {
                                        next = next.copy(
                                            availableUpdate = event.update,
                                            updateStatus = DaemonUpdateStatus.Idle,
                                            updateError = null
                                        )
                                    }

                                    is DaemonEvent.UpdateInstalling -> {
                                        next = next.copy(
                                            updateStatus = DaemonUpdateStatus.Installing,
                                            updateError = null
                                        )
                                    }

                                    is DaemonEvent.UpdateInstalled -> {
                                        next = next.copy(
                                            updateStatus = DaemonUpdateStatus.Installed,
                                            updateError = null
                                        )
                                    }

                                    is DaemonEvent.UpdateFailed -> {
                                        next = next.copy(
                                            updateStatus = DaemonUpdateStatus.Failed,
                                            updateError = event.message
                                        )
                                    }

                                    is DaemonEvent.CommandRejected -> {
                                        next = next.copy(
                                            activities = appendActivity(
                                                next.activities,
                                                frame.envelope.sequence,
                                                event.message,
                                                true
                                            )
                                        )
                                    }

                                    DaemonEvent.Pong -> Unit
                                }
                                Transition(next)
                            }
                        }
                    }
                }

                is Event.SocketClosed -> when (from.phase) {
                    Phase.Disconnected -> Transition(from)
                    else -> Transition(
                        from.copy(
                            phase = Phase.Failed(
                                on.message ?: "The device connection closed."
                            )
                        )
                    )
                }

                is Event.TaskStartRequested -> {
                    val goal = on.goal.trim()
                    if (goal.isEmpty() || from.phase != Phase.Connected) {
                        Transition(from)
                    } else {
                        val taskId = UUID.randomUUID().toString()
                        Transition(
                            from.copy(selectedTaskId = taskId),
                            Effect.Send(
                                listOf(
                                    DaemonCommandEnvelope(
                                        taskId = taskId,
                                        command = DaemonCommand.TaskStart(goal)
                                    )
                                )
                            )
                        )
                    }
                }

                Event.TaskStopRequested -> {
                    val taskId = from.selectedTaskId ?: from.taskOrder.lastOrNull()
                    if (from.phase != Phase.Connected || taskId == null) {
                        Transition(from)
                    } else {
                        Transition(
                            from,
                            Effect.Send(
                                listOf(
                                    DaemonCommandEnvelope(
                                        taskId = taskId,
                                        command = DaemonCommand.TaskStop
                                    )
                                )
                            )
                        )
                    }
                }

                is Event.TaskSelected -> {
                    if (from.snapshots.containsKey(on.taskId)) {
                        Transition(from.copy(selectedTaskId = on.taskId))
                    } else {
                        Transition(from)
                    }
                }

                Event.UpdateInstallRequested -> {
                    val update = from.availableUpdate
                    if (from.phase != Phase.Connected || update == null) {
                        Transition(from)
                    } else {
                        Transition(
                            from.copy(
                                updateStatus = DaemonUpdateStatus.Installing,
                                updateError = null
                            ),
                            Effect.Send(
                                listOf(
                                    DaemonCommandEnvelope(
                                        command = DaemonCommand.UpdateInstall(
                                            tag = update.tag
                                        )
                                    )
                                )
                            )
                        )
                    }
                }

                Event.UpdateDismissed -> Transition(
                    from.copy(
                        availableUpdate = null,
                        updateStatus = DaemonUpdateStatus.Idle,
                        updateError = null
                    )
                )

                Event.RetryRequested -> Transition(
                    from.copy(
                        phase = Phase.Connecting,
                        lastSequence = null,
                        availableUpdate = if (
                            from.updateStatus == DaemonUpdateStatus.Installed
                        ) {
                            null
                        } else {
                            from.availableUpdate
                        },
                        updateStatus = if (
                            from.updateStatus == DaemonUpdateStatus.Installing ||
                            from.updateStatus == DaemonUpdateStatus.Installed
                        ) {
                            DaemonUpdateStatus.Idle
                        } else {
                            from.updateStatus
                        }
                    ),
                    Effect.Open
                )

                Event.DisconnectRequested -> Transition(
                    from.copy(phase = Phase.Disconnected),
                    Effect.Close
                )
            }

        private fun appendActivity(
            activities: List<DaemonActivity>,
            sequence: Long,
            text: String,
            isError: Boolean
        ): List<DaemonActivity> {
            val id = "event-$sequence"
            if (activities.any { it.id == id }) {
                return activities
            }
            val next = activities + DaemonActivity(id, text, isError)
            return if (next.size > 200) next.takeLast(200) else next
        }
    }
}