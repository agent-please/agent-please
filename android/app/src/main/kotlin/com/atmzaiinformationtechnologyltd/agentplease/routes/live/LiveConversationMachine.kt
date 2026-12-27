package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.Manifest
import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack as AndroidAudioTrack
import android.media.MediaMetadata
import android.media.MediaRecorder
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.documentfile.provider.DocumentFile
import com.atmzaiinformationtechnologyltd.agentplease.MainActivity
import com.atmzaiinformationtechnologyltd.agentplease.R
import aws.sdk.kotlin.runtime.auth.credentials.StaticCredentialsProvider
import aws.sdk.kotlin.services.bedrockruntime.BedrockRuntimeClient
import aws.sdk.kotlin.services.bedrockruntime.model.BidirectionalInputPayloadPart
import aws.sdk.kotlin.services.bedrockruntime.model.InvokeModelWithBidirectionalStreamInput
import aws.sdk.kotlin.services.bedrockruntime.model.InvokeModelWithBidirectionalStreamOutput
import aws.sdk.kotlin.services.bedrockruntime.model.InvokeModelWithBidirectionalStreamRequest
import aws.sdk.kotlin.services.bedrockruntime.model.ThrottlingException
import aws.smithy.kotlin.runtime.auth.awscredentials.Credentials
import aws.smithy.kotlin.runtime.http.engine.okhttp.OkHttpEngine
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.AgentPleaseApiError
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveAwsWebSocketTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveProvider
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveRelayWebSocketTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveSessionRequest
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveSessionResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.LiveWebRtcTransport
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransportActors
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransitionTransportMachine
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.UserTransition
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.UserTransitionResult
import java.nio.ByteBuffer
import java.util.Base64
import java.util.concurrent.TimeUnit
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.dropWhile
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.webrtc.AudioSource
import org.webrtc.AudioTrack
import org.webrtc.AudioTrackSink
import org.webrtc.DataChannel
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RtpReceiver
import org.webrtc.RtpTransceiver
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.audio.JavaAudioDeviceModule

data class LiveToolCall(
    val name: String,
    val callId: String,
    val contentId: String? = null,
    val argumentsJson: String = "{}"
) {
    fun arguments(): JsonObject? =
        try {
            Json.parseToJsonElement(argumentsJson).jsonObject
        } catch (_: Throwable) {
            null
        }
}

data class LiveToolResponse(
    val name: String,
    val callId: String,
    val contentId: String? = null,
    val responseJson: String
)

data class LiveToolIdentifier(val name: String, val callId: String, val contentId: String?) {
    val activityLabel: String
        get() = when (name) {
            FeedbackMachine.TOOL_NAME -> "Submit feedback"
            SearchMachine.TOOL_NAME -> "Search the web"
            ConversationStorageMachine.ARTIFACT_TOOL_NAME -> "Save artifact"
            ConversationStorageMachine.UPDATE_ARTIFACT_TOOL_NAME -> "Update artifact"
            "list_files" -> "List files"
            "read_file" -> "Read file"
            "write_file" -> "Write file"
            "create_directory" -> "Create directory"
            "delete_path" -> "Delete path"
            else -> "Tool call"
        }
}

class LiveConversationMachine(
    private val userId: String = "anonymous",
    initialState: State = State.Idle,
    private val actors: Actors,
    private val scope: CoroutineScope,
    initialContext: String? = null,
    private val savedConversation: ConversationRecord? = null,
    private val storageMachine: ConversationStorageMachine? = null
) {
    interface Transport {
        val events: Flow<TransportEvent>
        val provider: LiveProvider
        val usesPcmAudio: Boolean

        suspend fun connect()

        fun sendAudio(pcm16: ByteArray)

        fun sendVideo(jpeg: ByteArray, mimeType: String) = Unit

        fun sendText(text: String)

        fun sendToolResponse(
            response: LiveToolResponse
        ) = Unit

        suspend fun interrupt()

        suspend fun end()

        fun close()
    }

    sealed interface TransportEvent {
        data object Opened : TransportEvent
        data class Message(
            val payload: ByteArray
        ) : TransportEvent
        data class ToolCall(
            val call: LiveToolCall
        ) : TransportEvent
        data class Closed(
            val reason: String?
        ) : TransportEvent
        data class Failed(
            val message: String?,
            val statusCode: Int? = null
        ) : TransportEvent
    }

    enum class TranscriptRole {
        User,
        Assistant,
        Tool
    }

    enum class ToolActivityStatus(val label: String) {
        Started("Started"),
        Succeeded("Succeeded"),
        Failed("Failed"),
        Cancelled("Cancelled")
    }

    sealed interface State {
        data object Idle : State
        data object SignedOut : State
        data object RequestingPermission : State
        data class CreatingSession(
            val excludedProviders: Set<LiveProvider>,
            val context: String? = null,
            val conversationId: String? = null,
            val startedAt: Long? = null,
            val transcript: List<TranscriptEntry> = emptyList()
        ) : State
        data class Connecting(
            override val conversation: Conversation
        ) : Active
        data class Listening(
            override val conversation: Conversation
        ) : Active
        data class Thinking(
            override val conversation: Conversation
        ) : Active
        data class Speaking(
            override val conversation: Conversation
        ) : Active
        data class Reconnecting(
            override val conversation: Conversation
        ) : Active
        data class Failed(
            val message: String,
            val retryable: Boolean,
            val conversation: Conversation? = null
        ) : State
        data class Ended(
            val reason: String?,
            val conversation: Conversation? = null
        ) : State

        sealed interface Active : State {
            val conversation: Conversation
        }

        data class Conversation(
            val session: LiveSessionResponse,
            val transcript: List<TranscriptEntry> = emptyList(),
            val excludedProviders: Set<LiveProvider> = emptySet(),
            val assistantAudioStarted: Boolean = false,
            val conversationId: String? = null,
            val startedAt: Long? = null,
            val context: String? = null,
            val microphoneMuted: Boolean = false,
            val toolActivities: Map<LiveToolIdentifier, ToolActivityStatus> = emptyMap()
        )
    }

    data class TranscriptEntry(
        val role: TranscriptRole,
        val text: String
    )

    sealed interface Event {
        data object StartRequested : Event
        data object MicrophoneMuteToggled : Event
        data class MicrophonePermissionResult(
            val granted: Boolean
        ) : Event
        data class SessionCreated(
            val session: LiveSessionResponse
        ) : Event
        data class SessionCreationFailed(
            val message: String,
            val retryable: Boolean
        ) : Event
        data object TransportOpened : Event
        data class FolderShared(val shareIdentifier: String) : Event
        data class TransportMessage(
            val payload: ByteArray
        ) : Event
        data class ToolCallReceived(val call: LiveToolCall) : Event
        data class ToolResponseReceived(val response: LiveToolResponse) : Event
        data class TransportClosed(
            val reason: String?
        ) : Event
        data class TransportFailed(
            val message: String?,
            val statusCode: Int?
        ) : Event
        data class MicrophoneAudioCaptured(
            val pcm16: ByteArray
        ) : Event
        data class VisualFrameCaptured(
            val jpeg: ByteArray,
            val mimeType: String
        ) : Event
        data class MicrophoneFailed(val message: String) : Event
        data class AudioPlaybackFailed(val message: String) : Event
        data object InterruptRequested : Event
        data object EndRequested : Event
        data object RetryRequested : Event
        data object Dismissed : Event
        data object SessionExpired : Event
    }

    sealed interface Effect {
        data object RequestMicrophonePermission : Effect
        data class CreateSession(
            val excludedProviders: Set<LiveProvider>,
            val context: String? = null,
            val conversationId: String? = null,
            val startedAt: Long? = null
        ) : Effect
        data class ConnectTransport(
            val session: LiveSessionResponse
        ) : Effect
        data object StartMicrophone : Effect
        data class PlayAudio(val pcm16: ByteArray) : Effect
        data class SendAudio(val pcm16: ByteArray) : Effect
        data class SendText(val text: String) : Effect
        data class SendVideo(
            val jpeg: ByteArray,
            val mimeType: String
        ) : Effect
        data class EmitToolCall(
            val call: LiveToolCall
        ) : Effect
        data class SendToolResponse(val response: LiveToolResponse) : Effect
        data object Interrupt : Effect
        data object End : Effect
        data object StopConversation : Effect
        data object StartBackgroundAudio : Effect
        data object StopBackgroundAudio : Effect
        data class UpdateBackgroundAudio(
            val status: String,
            val isMuted: Boolean
        ) : Effect
        data class SaveConversation(
            val conversation: ConversationRecord
        ) : Effect
    }

    data class Transition(
        val state: State,
        val effect: Effect? = null,
        val finalConversation: State.Conversation? = null
    )

    data class Actors(
        val requestMicrophonePermission: suspend () -> Boolean,
        val createSession: suspend (
            excludedProviders: Set<LiveProvider>,
            sdpOffer: String?,
            context: String?
        ) -> LiveSessionResponse,
        val openTransport: suspend (
            session: LiveSessionResponse
        ) -> Transport,
        val microphoneAudio: () -> Flow<ByteArray>,
        val playAudio: suspend (ByteArray) -> Unit,
        val stopAudio: () -> Unit,
        val flushPlayback: () -> Unit,
        val saveConversation: suspend (ConversationRecord) -> Unit,
        val startBackgroundAudio: () -> Unit = {},
        val stopBackgroundAudio: () -> Unit = {},
        val updateBackgroundAudio: (String, Boolean) -> Unit = { _, _ -> },
        val recordDiagnostic: (String) -> Unit = {}
    )

    private val _state = MutableStateFlow(initialState)
    val state: StateFlow<State> = _state.asStateFlow()

    private var transport: Transport? = null
    var onToolCall: ((LiveToolCall) -> Unit)? = null
    private var transportEventsJob: Job? = null
    private var microphoneJob: Job? = null
    private var backgroundAudioActionsJob: Job? = null
    private var initialContext: String? = initialContext
    private var pendingContext: String? = null
    private var pendingConversationId: String? = null
    private var pendingStartedAt: Long? = null
    private var pendingTranscript: List<TranscriptEntry> = emptyList()
    private val playbackChannel =
        Channel<ByteArray>(Channel.UNLIMITED)
    private val conversationWrites = Channel<ConversationRecord>(Channel.UNLIMITED)

    init {
        scope.launch {
            for (conversation in conversationWrites) {
                try {
                    actors.saveConversation(conversation)
                } catch (error: CancellationException) {
                    throw error
                } catch (_: Exception) {
                }
            }
        }
        scope.launch {
            for (pcm16 in playbackChannel) {
                try {
                    actors.playAudio(pcm16)
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Throwable) {
                    send(
                        Event.AudioPlaybackFailed(
                            error.message ?: error.toString()
                        )
                    )
                }
            }
        }
    }

    fun sendToolResponse(
        response: LiveToolResponse
    ) {
        send(Event.ToolResponseReceived(response))
    }

    fun send(event: Event) {
        if (event == Event.StartRequested) {
            val previous = (_state.value as? State.Ended)?.conversation
            pendingTranscript = previous?.transcript ?: savedConversation?.messages.orEmpty().map {
                TranscriptEntry(
                    when (it.role) {
                        "user" -> TranscriptRole.User
                        "tool" -> TranscriptRole.Tool
                        else -> TranscriptRole.Assistant
                    },
                    it.text
                )
            }
            pendingContext = if (pendingTranscript.isNotEmpty() && previous != null) {
                ConversationRecord(
                    id = previous.conversationId ?: previous.session.sessionId,
                    userId = userId,
                    provider = previous.session.provider.value,
                    createdAt = previous.startedAt ?: 0,
                    updatedAt = previous.startedAt ?: 0,
                    messages = pendingTranscript.map { ConversationMessage(it.role.name.lowercase(), it.text) }
                ).contextText
            } else savedConversation?.contextText ?: initialContext
            pendingConversationId =
                previous?.let { it.conversationId ?: it.session.sessionId }
                    ?: savedConversation?.id
                    ?: java.util.UUID.randomUUID().toString()
            pendingStartedAt = previous?.startedAt ?: savedConversation?.createdAt ?: System.currentTimeMillis()
            initialContext = null
        }
        var transition = transition(_state.value, event)
        if (_state.value == State.RequestingPermission &&
            event is Event.MicrophonePermissionResult &&
            event.granted &&
            transition.state is State.CreatingSession
        ) {
            val request = State.CreatingSession(
                excludedProviders = emptySet(),
                context = pendingContext,
                conversationId = pendingConversationId,
                startedAt = pendingStartedAt,
                transcript = pendingTranscript
            )
            transition = Transition(
                request,
                Effect.CreateSession(
                    excludedProviders = emptySet(),
                    context = pendingContext,
                    conversationId = pendingConversationId,
                    startedAt = pendingStartedAt
                )
            )
        }
        val previousState = _state.value
        val previousConversation = previousState.conversationOrNull
        _state.value = transition.state
        when (event) {
            is Event.SessionCreated -> actors.recordDiagnostic("Session created; provider=${event.session.provider.value}")
            Event.TransportOpened -> actors.recordDiagnostic("Transport opened")
            is Event.TransportClosed -> actors.recordDiagnostic("Transport closed")
            is Event.TransportFailed -> actors.recordDiagnostic("Transport failed; HTTP status=${event.statusCode ?: "none"}")
            Event.MicrophoneMuteToggled -> (transition.state as? State.Active)?.let {
                actors.recordDiagnostic("Microphone muted=${it.conversation.microphoneMuted}")
            }
            else -> Unit
        }
        if (previousState::class != transition.state::class) {
            actors.recordDiagnostic("State ${previousState::class.simpleName} -> ${transition.state::class.simpleName}")
        }
        if (previousState is State.Active && previousConversation != null &&
            (transition.state !is State.Active || transition.effect is Effect.CreateSession)
        ) {
            storageMachine?.send(ConversationStorageMachine.Event.ArtifactConversationEnded(
                previousConversation.conversationId ?: previousConversation.session.sessionId
            ))
        }
        val currentConversation = transition.finalConversation ?: transition.state.conversationOrNull
            ?: (transition.state as? State.CreatingSession)?.let { creating ->
                previousConversation?.copy(transcript = creating.transcript)
            }
        val backgroundAudioStatus = when (val state = transition.state) {
            State.RequestingPermission -> "Starting…"
            is State.CreatingSession -> "Starting…"
            is State.Connecting -> "Connecting…"
            is State.Listening -> "Listening"
            is State.Thinking -> "Thinking…"
            is State.Speaking -> "Speaking"
            is State.Reconnecting -> "Reconnecting…"
            else -> null
        }
        val currentMicrophoneMuted =
            transition.state.conversationOrNull?.microphoneMuted ?: false
        if (
            backgroundAudioStatus != null &&
            (previousState::class != transition.state::class ||
                previousConversation?.microphoneMuted !=
                transition.state.conversationOrNull?.microphoneMuted)
        ) {
            run(
                Effect.UpdateBackgroundAudio(
                    backgroundAudioStatus,
                    currentMicrophoneMuted
                )
            )
        }
        val isTerminal = transition.state is State.Ended || transition.state is State.Failed ||
            transition.finalConversation != null
        if (currentConversation != null &&
            currentConversation.transcript.isNotEmpty() &&
            (currentConversation.transcript !=
                previousConversation?.transcript || isTerminal)
        ) {
            val now = System.currentTimeMillis()
            run(
                Effect.SaveConversation(
                    ConversationRecord(
                        id = currentConversation.conversationId
                            ?: currentConversation.session.sessionId,
                        userId = userId,
                        provider = currentConversation.session.provider.value,
                        createdAt = currentConversation.startedAt ?: now,
                        updatedAt = now,
                        messages = currentConversation.transcript.map {
                            ConversationMessage(
                                role = it.role.name.lowercase(),
                                text = it.text
                            )
                        }
                    )
                )
            )
        }
        transition.effect?.let(::run)
    }

    private val State.conversationOrNull: State.Conversation?
        get() =
            when (this) {
                is State.Active -> conversation
                is State.Failed -> conversation
                is State.Ended -> conversation
                else -> null
            }

    fun dispose() {
        if (_state.value is State.Active) send(Event.EndRequested)
        val conversation = _state.value.conversationOrNull
        if (conversation != null) {
            storageMachine?.send(ConversationStorageMachine.Event.ArtifactConversationEnded(
                conversation.conversationId ?: conversation.session.sessionId
            ))
        }
        stopTransport()
        stopMicrophone()
        playbackChannel.close()
        conversationWrites.close()
        actors.stopAudio()
        backgroundAudioActionsJob?.cancel()
        backgroundAudioActionsJob = null
        actors.stopBackgroundAudio()
    }

    private fun run(effect: Effect) {
        when (effect) {
            is Effect.SendText -> transport?.sendText(effect.text)
            Effect.RequestMicrophonePermission ->
                scope.launch {
                    val granted = try {
                        actors.requestMicrophonePermission()
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        false
                    }
                    send(
                        Event.MicrophonePermissionResult(granted)
                    )
                }
            is Effect.CreateSession ->
                scope.launch {
                    stopTransport()
                    stopMicrophone()
                    actors.flushPlayback()
                    actors.stopAudio()
                    run(Effect.StopBackgroundAudio)
                    run(Effect.StartBackgroundAudio)
                    try {
                        val session = actors.createSession(
                            effect.excludedProviders,
                            null,
                            effect.context
                        )
                        send(Event.SessionCreated(session))
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.SessionCreationFailed(
                                message = error.message
                                    ?: error.toString(),
                                retryable =
                                    (error as? AgentPleaseApiError)
                                        ?.statusCode == 429
                            )
                        )
                    }
                }
            is Effect.ConnectTransport ->
                scope.launch {
                    val connection = try {
                        actors.openTransport(effect.session)
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.TransportFailed(
                                message = error.message
                                    ?: error.toString(),
                                statusCode = null
                            )
                        )
                        return@launch
                    }
                    transport = connection
                    transportEventsJob?.cancel()
                    transportEventsJob = scope.launch {
                        connection.events.collect { event ->
                            when (event) {
                                TransportEvent.Opened ->
                                    send(Event.TransportOpened)
                                is TransportEvent.Message ->
                                    send(
                                        Event.TransportMessage(
                                            event.payload
                                        )
                                    )
                                is TransportEvent.ToolCall ->
                                    send(Event.ToolCallReceived(event.call))
                                is TransportEvent.Closed ->
                                    send(
                                        Event.TransportClosed(
                                            event.reason
                                        )
                                    )
                                is TransportEvent.Failed ->
                                    send(
                                        Event.TransportFailed(
                                            message = event.message,
                                            statusCode =
                                                event.statusCode
                                        )
                                    )
                            }
                        }
                    }
                    try {
                        connection.connect()
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.TransportFailed(
                                message = error.message
                                    ?: error.toString(),
                                statusCode = null
                            )
                        )
                    }
                }
            Effect.StartMicrophone -> {
                microphoneJob?.cancel()
                microphoneJob = scope.launch {
                    try {
                        actors.microphoneAudio().collect { pcm16 ->
                            send(
                                Event.MicrophoneAudioCaptured(pcm16)
                            )
                        }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.MicrophoneFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
                }
            }
            is Effect.EmitToolCall -> {
                actors.recordDiagnostic("Tool dispatched: ${effect.call.name}")
                val conversation = (_state.value as? State.Active)?.conversation
                if ((effect.call.name == ConversationStorageMachine.ARTIFACT_TOOL_NAME ||
                        effect.call.name == ConversationStorageMachine.UPDATE_ARTIFACT_TOOL_NAME) &&
                    storageMachine != null && conversation != null
                ) {
                    val now = System.currentTimeMillis()
                    val requestingTransport = transport
                    storageMachine.send(ConversationStorageMachine.Event.ArtifactRequested(
                        call = effect.call,
                        conversation = ConversationRecord(
                            id = conversation.conversationId ?: conversation.session.sessionId,
                            userId = userId,
                            provider = conversation.session.provider.value,
                            createdAt = conversation.startedAt ?: now,
                            updatedAt = now,
                            messages = conversation.transcript.map {
                                ConversationMessage(it.role.name.lowercase(), it.text)
                            }
                        ),
                        respond = { response ->
                            if (transport === requestingTransport && _state.value is State.Active) {
                                sendToolResponse(response)
                            }
                        }
                    ))
                } else {
                    val handler = onToolCall
                    if (handler != null) {
                        handler(effect.call)
                    } else {
                        val call = effect.call
                        sendToolResponse(LiveToolResponse(
                            call.name, call.callId, call.contentId,
                            """{"status":"error","error":"This tool is not available right now."}"""
                        ))
                    }
                }
            }
            is Effect.SendToolResponse -> {
                actors.recordDiagnostic("Sending tool result: ${effect.response.name}")
                transport?.sendToolResponse(effect.response)
            }
            is Effect.PlayAudio ->
                playbackChannel.trySend(effect.pcm16)
            is Effect.SendAudio ->
                transport?.sendAudio(effect.pcm16)
            is Effect.SendVideo ->
                transport?.sendVideo(
                    effect.jpeg,
                    effect.mimeType
                )
            Effect.Interrupt ->
                scope.launch {
                    try {
                        transport?.interrupt()
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Throwable) {
                    }
                    actors.flushPlayback()
                }
            Effect.End ->
                scope.launch {
                    try {
                        transport?.end()
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Throwable) {
                    }
                    stopTransport()
                    stopMicrophone()
                    actors.flushPlayback()
                    actors.stopAudio()
                    run(Effect.StopBackgroundAudio)
                }
            Effect.StopConversation -> {
                stopTransport()
                stopMicrophone()
                actors.flushPlayback()
                actors.stopAudio()
                run(Effect.StopBackgroundAudio)
            }
            Effect.StartBackgroundAudio -> {
                backgroundAudioActionsJob?.cancel()
                backgroundAudioActionsJob = scope.launch {
                    LiveConversationService.actions.collect { action ->
                        when (action) {
                            LiveConversationServiceAction.ToggleMute ->
                                send(Event.MicrophoneMuteToggled)
                            LiveConversationServiceAction.End ->
                                send(Event.EndRequested)
                        }
                    }
                }
                actors.startBackgroundAudio()
            }
            Effect.StopBackgroundAudio -> {
                backgroundAudioActionsJob?.cancel()
                backgroundAudioActionsJob = null
                actors.stopBackgroundAudio()
            }
            is Effect.UpdateBackgroundAudio ->
                actors.updateBackgroundAudio(
                    effect.status,
                    effect.isMuted
                )
            is Effect.SaveConversation -> conversationWrites.trySend(effect.conversation)
        }
    }

    private fun stopTransport() {
        transportEventsJob?.cancel()
        transportEventsJob = null
        transport?.close()
        transport = null
    }

    private fun stopMicrophone() {
        microphoneJob?.cancel()
        microphoneJob = null
    }

    companion object {
        private fun State.withConversation(
            conversation: State.Conversation
        ): State =
            when (this) {
                is State.Connecting ->
                    copy(conversation = conversation)
                is State.Listening ->
                    copy(conversation = conversation)
                is State.Thinking ->
                    copy(conversation = conversation)
                is State.Speaking ->
                    copy(conversation = conversation)
                is State.Reconnecting ->
                    copy(conversation = conversation)
                else -> this
            }

        fun transition(from: State, on: Event): Transition {
            val result = when (from) {
                State.Idle -> when (on) {
                    Event.StartRequested ->
                        Transition(
                            State.RequestingPermission,
                            Effect.RequestMicrophonePermission
                        )
                    else -> Transition(from)
                }
                State.SignedOut -> Transition(from)
                State.RequestingPermission -> when (on) {
                    is Event.MicrophonePermissionResult ->
                        if (on.granted) {
                            Transition(
                                State.CreatingSession(emptySet()),
                                Effect.CreateSession(emptySet())
                            )
                        } else {
                            Transition(
                                State.Failed(
                                    message =
                                        "Microphone permission is required for a live conversation.",
                                    retryable = true
                                )
                            )
                        }
                    else -> Transition(from)
                }
                is State.CreatingSession -> when (on) {
                    is Event.SessionCreated -> {
                        val conversation = State.Conversation(
                            session = on.session,
                            excludedProviders =
                                from.excludedProviders,
                            conversationId =
                                from.conversationId,
                            startedAt =
                                from.startedAt,
                            context = from.context,
                            transcript = from.transcript
                        )
                        Transition(
                            State.Connecting(conversation),
                            Effect.ConnectTransport(on.session)
                        )
                    }
                    is Event.SessionCreationFailed ->
                        Transition(
                            State.Failed(
                                message = on.message,
                                retryable = on.retryable
                            )
                        )
                    else -> Transition(from)
                }
                is State.Active -> when (on) {
                    is Event.ToolCallReceived -> {
                        val call = on.call
                        val identifier = LiveToolIdentifier(call.name, call.callId, call.contentId)
                        val conversation = from.conversation
                        if (from is State.Reconnecting || identifier in conversation.toolActivities) {
                            Transition(from)
                        } else {
                            Transition(
                                from.withConversation(conversation.copy(
                                    transcript = conversation.transcript + TranscriptEntry(
                                        TranscriptRole.Tool,
                                        "${identifier.activityLabel} — ${ToolActivityStatus.Started.label}"
                                    ),
                                    toolActivities = conversation.toolActivities + (identifier to ToolActivityStatus.Started)
                                )),
                                Effect.EmitToolCall(call)
                            )
                        }
                    }
                    is Event.ToolResponseReceived -> {
                        val response = on.response
                        val identifier = LiveToolIdentifier(response.name, response.callId, response.contentId)
                        val conversation = from.conversation
                        if (conversation.toolActivities[identifier] != ToolActivityStatus.Started) {
                            Transition(from)
                        } else {
                            val status = runCatching {
                                Json.parseToJsonElement(response.responseJson).jsonObject["status"]
                                    ?.jsonPrimitive?.contentOrNull
                            }.getOrNull()
                            val outcome = when (status) {
                                "ok", "saved", "updated", "submitted", "success" -> ToolActivityStatus.Succeeded
                                "cancelled", "canceled" -> ToolActivityStatus.Cancelled
                                else -> ToolActivityStatus.Failed
                            }
                            Transition(
                                from.withConversation(conversation.copy(
                                    transcript = conversation.transcript + TranscriptEntry(
                                        TranscriptRole.Tool, "${identifier.activityLabel} — ${outcome.label}"
                                    ),
                                    toolActivities = conversation.toolActivities + (identifier to outcome)
                                )),
                                Effect.SendToolResponse(response)
                            )
                        }
                    }
                    is Event.FolderShared -> Transition(
                        from,
                        Effect.SendText(
                            "I shared a folder for this conversation. Its file-tool shareId is ${on.shareIdentifier}."
                        )
                    )
                    Event.MicrophoneMuteToggled -> {
                        val conversation = from.conversation.copy(
                            microphoneMuted =
                                !from.conversation.microphoneMuted
                        )
                        Transition(
                            from.withConversation(conversation)
                        )
                    }
                    is Event.MicrophoneAudioCaptured ->
                        if (from.conversation.microphoneMuted) {
                            Transition(from)
                        } else {
                            Transition(
                                from,
                                Effect.SendAudio(on.pcm16)
                            )
                        }
                    is Event.VisualFrameCaptured ->
                        Transition(
                            from,
                            Effect.SendVideo(
                                on.jpeg,
                                on.mimeType
                            )
                        )
                    Event.TransportOpened ->
                        if (from is State.Connecting) {
                            Transition(
                                State.Listening(
                                    from.conversation
                                ),
                                Effect.StartMicrophone
                            )
                        } else {
                            Transition(from)
                        }
                    is Event.TransportMessage -> {
                        if (from is State.Connecting ||
                            from is State.Reconnecting
                        ) {
                            Transition(from)
                        } else {
                            val transition = try {
                                val protocolJson = Json {
                                    ignoreUnknownKeys = true
                                    isLenient = true
                                }
                                var audio: ByteArray? = null
                                var transcriptRole:
                                    TranscriptRole? = null
                                var transcriptText: String? = null
                                var transcriptIsDelta = false
                                var transcriptAppendWithSpace =
                                    false
                                var turnComplete = false
                                var sessionEnded = false
                                var sessionEndedReason:
                                    String? = null
                                var isError = false
                                var errorCode = "unknown"
                                var errorMessage =
                                    "The live provider reported an error."
                                var errorRetryable = false
                                var toolCall:
                                    LiveToolCall? = null
                                val text =
                                    on.payload.decodeToString()
                                val isAws =
                                    from.conversation.session
                                        .transport.actualInstance is
                                        LiveAwsWebSocketTransport
                                if (isAws) {
                                    if (!text.trimStart()
                                            .startsWith("{")
                                    ) {
                                        audio = on.payload
                                    } else {
                                        val root =
                                            protocolJson
                                                .parseToJsonElement(
                                                    text
                                                ).jsonObject
                                        val event =
                                            root["event"]
                                                ?.jsonObject
                                        when {
                                            event?.get(
                                                "audioOutput"
                                            ) != null -> {
                                                val content =
                                                    event[
                                                        "audioOutput"
                                                    ]?.jsonObject
                                                        ?.get(
                                                            "content"
                                                        )?.jsonPrimitive
                                                        ?.contentOrNull
                                                audio = content?.let {
                                                    Base64
                                                        .getDecoder()
                                                        .decode(it)
                                                }
                                            }
                                            event?.get(
                                                "textOutput"
                                            ) != null -> {
                                                transcriptRole =
                                                    TranscriptRole
                                                        .Assistant
                                                transcriptText =
                                                    event[
                                                        "textOutput"
                                                    ]?.jsonObject
                                                        ?.get(
                                                            "content"
                                                        )?.jsonPrimitive
                                                        ?.contentOrNull
                                                transcriptIsDelta = true
                                                transcriptAppendWithSpace =
                                                    true
                                            }
                                            event?.get("toolUse") != null -> {
                                                val toolUse =
                                                    event["toolUse"]
                                                        ?.jsonObject
                                                val name =
                                                    toolUse?.get(
                                                        "toolName"
                                                    )?.jsonPrimitive
                                                        ?.contentOrNull
                                                val callId =
                                                    toolUse?.get(
                                                        "toolUseId"
                                                    )?.jsonPrimitive
                                                        ?.contentOrNull
                                                val contentId =
                                                    toolUse?.get(
                                                        "contentId"
                                                    )?.jsonPrimitive
                                                        ?.contentOrNull
                                                if (name != null &&
                                                    callId != null
                                                ) {
                                                    toolCall = LiveToolCall(
                                                        name = name,
                                                        callId = callId,
                                                        contentId = contentId,
                                                        argumentsJson =
                                                            toolUse["content"]
                                                                ?.jsonPrimitive
                                                                ?.contentOrNull
                                                                ?: "{}"
                                                    )
                                                }
                                            }
                                            event?.get(
                                                "completionEnd"
                                            ) != null ->
                                                turnComplete = true
                                            event?.get(
                                                "sessionEnd"
                                            ) != null ->
                                                sessionEnded = true
                                            event?.get(
                                                "error"
                                            ) != null -> {
                                                val error =
                                                    event[
                                                        "error"
                                                    ]?.jsonObject
                                                isError = true
                                                errorCode =
                                                    error?.get(
                                                        "code"
                                                    )?.jsonPrimitive
                                                        ?.contentOrNull
                                                        ?: "unknown"
                                                errorMessage =
                                                    error?.get(
                                                        "message"
                                                    )?.jsonPrimitive
                                                        ?.contentOrNull
                                                        ?: "The live provider reported an error."
                                                errorRetryable =
                                                    error?.get(
                                                        "retryable"
                                                    )?.jsonPrimitive
                                                        ?.contentOrNull
                                                        ?.toBooleanStrictOrNull()
                                                        ?: false
                                            }
                                        }
                                    }
                                } else if (!text.trimStart()
                                        .startsWith("{")
                                ) {
                                    audio = on.payload
                                } else {
                                    val root =
                                        protocolJson
                                            .parseToJsonElement(
                                                text
                                            ).jsonObject
                                    val type =
                                        root["type"]
                                            ?.jsonPrimitive
                                            ?.contentOrNull
                                    when (type) {
                                        "audio" ->
                                            audio =
                                                root["audio"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                                    ?.let {
                                                        Base64
                                                            .getDecoder()
                                                            .decode(it)
                                                    }
                                        "response.audio.delta",
                                        "response.output_audio.delta" ->
                                            audio =
                                                root["delta"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                                    ?.let {
                                                        Base64
                                                            .getDecoder()
                                                            .decode(it)
                                                    }
                                        "tool_call" -> {
                                            val name =
                                                root["name"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                            val callId =
                                                root["callId"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                            val arguments = root["arguments"]
                                            if (name != null &&
                                                callId != null
                                            ) {
                                                toolCall = LiveToolCall(
                                                    name = name,
                                                    callId = callId,
                                                    argumentsJson =
                                                        arguments?.toString()
                                                            ?: "{}"
                                                )
                                            }
                                        }
                                        "response.function_call_arguments.done" -> {
                                            val name =
                                                root["name"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                            val callId =
                                                root["call_id"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                            val arguments =
                                                root["arguments"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                            if (name != null &&
                                                callId != null
                                            ) {
                                                toolCall = LiveToolCall(
                                                    name = name,
                                                    callId = callId,
                                                    argumentsJson =
                                                        arguments ?: "{}"
                                                )
                                            }
                                        }
                                        "transcript" -> {
                                            transcriptRole =
                                                when (
                                                    root["role"]
                                                        ?.jsonPrimitive
                                                        ?.contentOrNull
                                                        ?.lowercase()
                                                ) {
                                                    "user" ->
                                                        TranscriptRole
                                                            .User
                                                    "assistant" ->
                                                        TranscriptRole
                                                            .Assistant
                                                    else -> null
                                                }
                                            transcriptText =
                                                root["text"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                        }
                                        "response.audio_transcript.delta",
                                        "response.output_audio_transcript.delta" -> {
                                            transcriptRole =
                                                TranscriptRole
                                                    .Assistant
                                            transcriptText =
                                                root["delta"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                            transcriptIsDelta = true
                                        }
                                        "conversation.item.input_audio_transcription.completed" -> {
                                            transcriptRole =
                                                TranscriptRole.User
                                            transcriptText =
                                                root["transcript"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                        }
                                        "turn_complete",
                                        "response.done" ->
                                            turnComplete = true
                                        "session_ended",
                                        "session.ended" -> {
                                            sessionEnded = true
                                            sessionEndedReason =
                                                root["reason"]
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                                    ?.takeIf {
                                                        it.isNotBlank()
                                                    }
                                        }
                                        "error" -> {
                                            val error =
                                                root["error"]
                                                    ?.jsonObject
                                            isError = true
                                            errorCode =
                                                error?.get("code")
                                                    ?.jsonPrimitive
                                                    ?.contentOrNull
                                                    ?: "unknown"
                                            errorMessage =
                                                error?.get(
                                                    "message"
                                                )?.jsonPrimitive
                                                    ?.contentOrNull
                                                    ?: "The live provider reported an error."
                                            errorRetryable =
                                                error?.get(
                                                    "retryable"
                                                )?.jsonPrimitive
                                                    ?.contentOrNull
                                                    ?.toBooleanStrictOrNull()
                                                    ?: false
                                        }
                                    }
                                }
                                when {
                                    toolCall != null -> transition(from, Event.ToolCallReceived(toolCall))
                                    audio != null ->
                                        Transition(
                                            State.Speaking(
                                                from.conversation
                                                    .copy(
                                                        assistantAudioStarted =
                                                            true
                                                    )
                                            ),
                                            Effect.PlayAudio(audio)
                                        )
                                    transcriptRole != null &&
                                        transcriptText != null -> {
                                        val previous =
                                            from.conversation.transcript
                                                .lastOrNull()
                                        val transcript =
                                            if (previous != null &&
                                                previous.role ==
                                                transcriptRole
                                            ) {
                                                val needsSpace =
                                                    if (transcriptIsDelta) {
                                                        transcriptAppendWithSpace
                                                    } else {
                                                        true
                                                    }
                                                val hasBoundaryWhitespace =
                                                    previous.text.lastOrNull()
                                                        ?.isWhitespace() == true ||
                                                        transcriptText
                                                            .orEmpty()
                                                            .firstOrNull()
                                                            ?.isWhitespace() == true
                                                val separator =
                                                    if (needsSpace &&
                                                        !hasBoundaryWhitespace
                                                    ) {
                                                        " "
                                                    } else {
                                                        ""
                                                    }
                                                previous.copy(
                                                    text = previous.text +
                                                        separator +
                                                        transcriptText
                                                            .orEmpty()
                                                )
                                            } else {
                                                TranscriptEntry(
                                                    transcriptRole,
                                                    transcriptText
                                                        .orEmpty()
                                                )
                                            }
                                        val transcriptEntries =
                                            if (previous != null &&
                                                previous.role ==
                                                transcriptRole
                                            ) {
                                                from.conversation.transcript
                                                    .dropLast(1) + transcript
                                            } else {
                                                from.conversation.transcript +
                                                    transcript
                                            }
                                        val conversation =
                                            from.conversation.copy(
                                                transcript =
                                                    transcriptEntries
                                            )
                                            val next =
                                                when (transcriptRole) {
                                                    TranscriptRole
                                                        .User ->
                                                        State.Thinking(
                                                            conversation
                                                        )
                                                    else ->
                                                        State.Speaking(
                                                            conversation
                                                        )
                                                }
                                            Transition(next)
                                        }
                                    turnComplete -> {
                                        val next =
                                            when (from) {
                                                is State.Thinking,
                                                is State.Speaking ->
                                                    State.Listening(
                                                        from.conversation
                                                    )
                                                else -> from
                                            }
                                        Transition(next)
                                    }
                                    sessionEnded ->
                                        Transition(
                                            State.Ended(
                                                sessionEndedReason,
                                                from.conversation
                                            ),
                                            Effect.End
                                        )
                                    isError -> {
                                        val conversation =
                                            from.conversation
                                        val provider =
                                            conversation
                                                .session.provider
                                        if (!conversation
                                                .assistantAudioStarted &&
                                            (errorRetryable ||
                                                errorCode == "429" ||
                                                errorCode ==
                                                "rate_limit" ||
                                                errorCode ==
                                                "rate_limited") &&
                                            provider !in
                                            conversation
                                                .excludedProviders
                                        ) {
                                            val excluded =
                                                conversation
                                                    .excludedProviders +
                                                    provider
                                            Transition(
                                                State.CreatingSession(
                                                    excludedProviders =
                                                        excluded,
                                                    context =
                                                        conversation.context,
                                                    conversationId =
                                                        conversation
                                                            .conversationId,
                                                    startedAt =
                                                        conversation.startedAt
                                                ),
                                                Effect.CreateSession(
                                                    excludedProviders =
                                                        excluded,
                                                    context =
                                                        conversation.context,
                                                    conversationId =
                                                        conversation
                                                            .conversationId,
                                                    startedAt =
                                                        conversation.startedAt
                                                )
                                            )
                                        } else {
                                            Transition(
                                                State.Failed(
                                                    message =
                                                        errorMessage,
                                                    retryable =
                                                        errorRetryable,
                                                    conversation =
                                                        conversation
                                                ),
                                                Effect.StopConversation
                                            )
                                        }
                                    }
                                    else -> Transition(from)
                                }
                            } catch (_: Exception) {
                                Transition(from)
                            }
                            transition
                        }
                    }
                    is Event.TransportClosed -> {
                        val conversation = from.conversation
                        val provider =
                            conversation.session.provider
                        val reason = on.reason
                            ?.takeIf { it.isNotBlank() }
                        when {
                            from is State.Reconnecting ->
                                Transition(from)
                            from is State.Connecting -> {
                                if (!conversation
                                        .assistantAudioStarted &&
                                    provider !in
                                    conversation.excludedProviders
                                ) {
                                    val excluded =
                                        conversation
                                            .excludedProviders +
                                            provider
                                    Transition(
                                        State.CreatingSession(
                                            excludedProviders =
                                                excluded,
                                            context =
                                                conversation.context,
                                            conversationId =
                                                conversation
                                                    .conversationId,
                                            startedAt =
                                                conversation.startedAt
                                        ),
                                        Effect.CreateSession(
                                            excludedProviders =
                                                excluded,
                                            context =
                                                conversation.context,
                                            conversationId =
                                                conversation
                                                    .conversationId,
                                            startedAt =
                                                conversation.startedAt
                                        )
                                    )
                                } else {
                                    Transition(
                                        State.Failed(
                                            message =
                                                reason
                                                    ?: "The connection closed.",
                                            retryable = false,
                                            conversation =
                                                conversation
                                        ),
                                        Effect.StopConversation
                                    )
                                }
                            }
                            !conversation.assistantAudioStarted &&
                                provider in
                                conversation.excludedProviders ->
                                Transition(
                                    State.Failed(
                                        message =
                                            reason
                                                ?: "The connection closed.",
                                        retryable = false,
                                        conversation =
                                            conversation
                                    ),
                                    Effect.StopConversation
                                )
                            else -> {
                                val reconnectProviders =
                                    if (conversation
                                            .assistantAudioStarted
                                    ) {
                                        LiveProvider.entries
                                            .toSet() - provider
                                    } else {
                                        conversation
                                            .excludedProviders
                                    }
                                Transition(
                                    State.Reconnecting(
                                        conversation
                                    ),
                                    Effect.CreateSession(
                                        excludedProviders =
                                            reconnectProviders,
                                        context =
                                            conversation.context,
                                        conversationId =
                                            conversation
                                                .conversationId,
                                        startedAt =
                                            conversation.startedAt
                                    )
                                )
                            }
                        }
                    }
                    is Event.TransportFailed -> {
                        val conversation = from.conversation
                        val provider =
                            conversation.session.provider
                        val rateLimited =
                            on.statusCode == 429
                        val baseFailureMessage =
                            on.message
                                ?.takeIf { it.isNotBlank() }
                                ?: "The live connection failed."
                        val failureMessage =
                            if (on.statusCode != null) {
                                "$baseFailureMessage (HTTP ${on.statusCode})"
                            } else {
                                baseFailureMessage
                            }
                        when {
                            from is State.Reconnecting ->
                                Transition(from)
                            from is State.Connecting -> {
                                if (!conversation
                                        .assistantAudioStarted &&
                                    provider !in
                                    conversation.excludedProviders
                                ) {
                                    val excluded =
                                        conversation
                                            .excludedProviders +
                                            provider
                                    Transition(
                                        State.CreatingSession(
                                            excludedProviders =
                                                excluded,
                                            context =
                                                conversation.context,
                                            conversationId =
                                                conversation
                                                    .conversationId,
                                            startedAt =
                                                conversation.startedAt
                                        ),
                                        Effect.CreateSession(
                                            excludedProviders =
                                                excluded,
                                            context =
                                                conversation.context,
                                            conversationId =
                                                conversation
                                                    .conversationId,
                                            startedAt =
                                                conversation.startedAt
                                        )
                                    )
                                } else {
                                    Transition(
                                        State.Failed(
                                            message =
                                                failureMessage,
                                            retryable =
                                                rateLimited,
                                            conversation =
                                                conversation
                                        ),
                                        Effect.StopConversation
                                    )
                                }
                            }
                            !conversation.assistantAudioStarted &&
                                provider !in
                                conversation.excludedProviders -> {
                                val excluded =
                                    conversation
                                        .excludedProviders + provider
                                Transition(
                                    State.CreatingSession(
                                        excludedProviders =
                                            excluded,
                                        context =
                                            conversation.context,
                                        conversationId =
                                            conversation
                                                .conversationId,
                                        startedAt =
                                            conversation.startedAt
                                    ),
                                    Effect.CreateSession(
                                        excludedProviders =
                                            excluded,
                                        context =
                                            conversation.context,
                                        conversationId =
                                            conversation
                                                .conversationId,
                                        startedAt =
                                            conversation.startedAt
                                    )
                                )
                            }
                            !conversation.assistantAudioStarted ->
                                Transition(
                                    State.Failed(
                                        message = failureMessage,
                                        retryable = rateLimited,
                                        conversation =
                                            conversation
                                    ),
                                    Effect.StopConversation
                                )
                            else -> {
                                val reconnectProviders =
                                    LiveProvider.entries.toSet() -
                                        provider
                                Transition(
                                    State.Reconnecting(
                                        conversation
                                    ),
                                    Effect.CreateSession(
                                        excludedProviders =
                                            reconnectProviders,
                                        context =
                                            conversation.context,
                                        conversationId =
                                            conversation
                                                .conversationId,
                                        startedAt =
                                            conversation.startedAt
                                    )
                                )
                            }
                        }
                    }
                    is Event.SessionCreated ->
                        if (from is State.Reconnecting) {
                            val conversation =
                                from.conversation.copy(
                                    session = on.session
                                )
                            Transition(
                                State.Connecting(conversation),
                                Effect.ConnectTransport(on.session)
                            )
                        } else {
                            Transition(from)
                        }
                    is Event.SessionCreationFailed ->
                        if (from is State.Reconnecting) {
                            Transition(
                                State.Failed(
                                    message = on.message,
                                    retryable = on.retryable,
                                    conversation = from.conversation
                                ),
                                Effect.StopConversation
                            )
                        } else {
                            Transition(from)
                        }
                    is Event.MicrophoneFailed ->
                        Transition(
                            State.Failed(
                                message = on.message,
                                retryable = true,
                                conversation = from.conversation
                            ),
                            Effect.StopConversation
                        )
                    is Event.AudioPlaybackFailed ->
                        Transition(
                            State.Failed(
                                message = on.message,
                                retryable = true,
                                conversation = from.conversation
                            ),
                            Effect.StopConversation
                        )
                    Event.InterruptRequested ->
                        if (from is State.Speaking) {
                            Transition(
                                State.Listening(from.conversation),
                                Effect.Interrupt
                            )
                        } else {
                            Transition(from)
                        }
                    Event.EndRequested ->
                        Transition(
                            State.Ended(
                                reason = null,
                                conversation = from.conversation
                            ),
                            Effect.End
                        )
                    Event.SessionExpired ->
                        Transition(
                            State.SignedOut,
                            Effect.End
                        )
                    else -> Transition(from)
                }
                is State.Failed -> when (on) {
                    Event.RetryRequested,
                    Event.StartRequested ->
                        Transition(
                            State.RequestingPermission,
                            Effect.RequestMicrophonePermission
                        )
                    Event.Dismissed -> Transition(State.Idle)
                    else -> Transition(from)
                }
                is State.Ended -> when (on) {
                    Event.StartRequested ->
                        Transition(
                            State.RequestingPermission,
                            Effect.RequestMicrophonePermission
                        )
                    Event.Dismissed -> Transition(State.Idle)
                    else -> Transition(from)
                }
            }
            if (from !is State.Active) return result
            val replacingTransport = result.effect is Effect.CreateSession
            val ended = result.state is State.Ended || result.state is State.Failed || result.state == State.SignedOut
            if (!replacingTransport && !ended) return result
            val conversation = from.conversation
            val cancellations = conversation.toolActivities.mapNotNull { (identifier, status) ->
                if (status == ToolActivityStatus.Started) {
                    TranscriptEntry(TranscriptRole.Tool, "${identifier.activityLabel} — ${ToolActivityStatus.Cancelled.label}")
                } else null
            }
            val updatedConversation = conversation.copy(
                transcript = conversation.transcript + cancellations,
                toolActivities = emptyMap()
            )
            val next = when (val state = result.state) {
                is State.Ended -> state.copy(conversation = updatedConversation)
                is State.Failed -> state.copy(conversation = updatedConversation)
                is State.CreatingSession -> state.copy(transcript = updatedConversation.transcript)
                is State.Reconnecting -> state.copy(conversation = updatedConversation)
                else -> state
            }
            return result.copy(
                state = next,
                finalConversation = updatedConversation.takeIf { next == State.SignedOut }
            )
        }
    }
}

private val webRtcInitializationLock = Any()

@Volatile
private var webRtcInitialized = false

private sealed interface OutboundAwsEvent {
    data class Audio(val pcm16: ByteArray) : OutboundAwsEvent
    data class Text(val text: String) : OutboundAwsEvent
    data class ToolResponse(
        val response: LiveToolResponse
    ) : OutboundAwsEvent
    data object Interrupt : OutboundAwsEvent
    data object End : OutboundAwsEvent
}

private val awsPromptStartJson =
    """
    {
      "event": {
        "promptStart": {
          "promptName": "prompt",
          "textOutputConfiguration": {
            "mediaType": "text/plain"
          },
          "audioOutputConfiguration": {
            "mediaType": "audio/lpcm",
            "sampleRateHertz": 24000,
            "sampleSizeBits": 16,
            "channelCount": 1,
            "voiceId": "tiffany",
            "encoding": "base64",
            "audioType": "SPEECH"
          },
          "toolUseOutputConfiguration": {
            "mediaType": "application/json"
          },
          "toolConfiguration": {
            "tools": [
              {
                "toolSpec": {
                  "name": "submit_feedback",
                  "description": "Send a bug report, feature request, or general feedback to the Agent Please team. Use only when the user explicitly asks to report a bug, request a feature, or give feedback. Collect a short title and a detailed description first, and classify the request as bug, feature, or feedback. The user will review and confirm the feedback before it is submitted. The feedback is posted as a public GitHub issue, so it must not include sensitive information.",
                  "inputSchema": {
                    "json": "{\"type\":\"object\",\"properties\":{\"kind\":{\"type\":\"string\",\"enum\":[\"bug\",\"feature\",\"feedback\"],\"description\":\"The kind of feedback: bug for a defect, feature for a requested capability, feedback for anything else.\"},\"title\":{\"type\":\"string\",\"description\":\"A short, specific issue title, at most 200 characters.\"},\"description\":{\"type\":\"string\",\"description\":\"What happened or what is wanted, including steps to reproduce, expected behavior, and actual behavior when relevant.\"}},\"required\":[\"kind\",\"title\",\"description\"]}"
                  }
                }
              },
              {
                "toolSpec": {
                  "name": "${ConversationStorageMachine.ARTIFACT_TOOL_NAME}",
                  "description": "Save text as an artifact for this conversation when the user asks for a file. The filename must not include a path. Wait for the save result before reporting success.",
                  "inputSchema": {
                    "json": "{\"type\":\"object\",\"properties\":{\"filename\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"}},\"required\":[\"filename\",\"content\"]}"
                  }
                }
              },
              {
                "toolSpec": {
                  "name": "${ConversationStorageMachine.UPDATE_ARTIFACT_TOOL_NAME}",
                  "description": "Replace the complete UTF-8 text of an existing artifact in this conversation. Use the exact filename, not a path. Wait for the result before reporting success.",
                  "inputSchema": {
                    "json": "{\"type\":\"object\",\"properties\":{\"filename\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"}},\"required\":[\"filename\",\"content\"]}"
                  }
                }
              },
              {
                "toolSpec": {
                  "name": "${SearchMachine.TOOL_NAME}",
                  "description": "${SearchMachine.TOOL_DESCRIPTION}",
                  "inputSchema": {
                    "json": "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\",\"description\":\"A concise web search query.\"}},\"required\":[\"query\"]}"
                  }
                }
              }
            ],
            "toolChoice": {
              "auto": {}
            }
          }
        }
      }
    }
    """.trimIndent().encodeToByteArray()

enum class LiveTransportPreference {
    Automatic,
    WebRtc
}

class MicrophonePermissionGateway(context: Context) {
    private val applicationContext = context.applicationContext

    private var permissionLauncher: (() -> Unit)? = null
    private var pending: CompletableDeferred<Boolean>? = null

    fun bind(launcher: () -> Unit) {
        permissionLauncher = launcher
    }

    fun onPermissionResult(granted: Boolean) {
        pending?.complete(granted)
        pending = null
    }

    suspend fun request(): Boolean {
        if (ContextCompat.checkSelfPermission(
                applicationContext,
                Manifest.permission.RECORD_AUDIO
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            return true
        }
        val launcher = permissionLauncher ?: return false
        val deferred = CompletableDeferred<Boolean>()
        pending?.cancel()
        pending = deferred
        withContext(Dispatchers.Main) { launcher() }
        return try {
            deferred.await()
        } finally {
            if (pending === deferred) {
                pending = null
            }
        }
    }
}

fun liveConversationActors(
    context: Context,
    transport: TransportActors,
    okHttpClient: OkHttpClient,
    permissionGateway: MicrophonePermissionGateway,
    scope: CoroutineScope,
    userId: String = "anonymous",
    transportPreference: LiveTransportPreference =
        LiveTransportPreference.Automatic,
    conversationStore: () -> ConversationStore? = { null },
    awsInputObserver: ((ByteArray) -> Unit)? = null
): LiveConversationMachine.Actors {
    val audioIo = lazy { LiveAudioIo(context) }
    var activeConnection: LiveConversationMachine.Transport? = null

    var webRtcPeerConnectionFactory: PeerConnectionFactory? = null
    var webRtcPeerConnection: PeerConnection? = null
    var webRtcAudioSource: AudioSource? = null
    var webRtcAudioTrack: AudioTrack? = null
    var webRtcDataChannel: DataChannel? = null
    var webRtcEvents:
        Channel<LiveConversationMachine.TransportEvent>? = null
    var webRtcGatheringDeferred: CompletableDeferred<Unit>? = null
    var webRtcPreparedSdp: String? = null
    var webRtcRemoteAudioTrack: AudioTrack? = null
    var webRtcAudioPlayoutInterrupted = false

    return LiveConversationMachine.Actors(
        recordDiagnostic = { message ->
            if (com.atmzaiinformationtechnologyltd.agentplease.BuildConfig.DEBUG) {
                android.util.Log.d("AgentPleaseLive", message)
            }
        },
        requestMicrophonePermission = permissionGateway::request,
        createSession = { excludedProviders, sdpOffer, sessionContext ->
            val offer = if (sdpOffer != null) {
                sdpOffer
            } else {
                try {
                    webRtcDataChannel?.let { channel ->
                        try {
                            channel.unregisterObserver()
                        } catch (_: Throwable) {
                        }
                        try {
                            channel.close()
                        } catch (_: Throwable) {
                        }
                        try {
                            channel.dispose()
                        } catch (_: Throwable) {
                        }
                    }
                    webRtcRemoteAudioTrack?.let { track ->
                        try {
                            track.dispose()
                        } catch (_: Throwable) {
                        }
                    }
                    webRtcAudioTrack?.let { track ->
                        try {
                            track.dispose()
                        } catch (_: Throwable) {
                        }
                    }
                    webRtcAudioSource?.let { source ->
                        try {
                            source.dispose()
                        } catch (_: Throwable) {
                        }
                    }
                    webRtcPeerConnection?.let { connection ->
                        try {
                            connection.close()
                        } catch (_: Throwable) {
                        }
                        try {
                            connection.dispose()
                        } catch (_: Throwable) {
                        }
                    }
                    webRtcEvents?.close()
                    webRtcDataChannel = null
                    webRtcRemoteAudioTrack = null
                    webRtcAudioTrack = null
                    webRtcAudioSource = null
                    webRtcPeerConnection = null
                    webRtcEvents = null
                    webRtcPreparedSdp = null

                    if (webRtcPeerConnectionFactory == null) {
                        synchronized(webRtcInitializationLock) {
                            if (!webRtcInitialized) {
                                PeerConnectionFactory.initialize(
                                    PeerConnectionFactory
                                        .InitializationOptions
                                        .builder(
                                            context.applicationContext
                                        )
                                        .createInitializationOptions()
                                )
                                webRtcInitialized = true
                            }
                        }
                        val audioModule =
                            JavaAudioDeviceModule.builder(
                                context.applicationContext
                            )
                                .setUseHardwareAcousticEchoCanceler(
                                    JavaAudioDeviceModule
                                        .isBuiltInAcousticEchoCancelerSupported()
                                )
                                .setUseHardwareNoiseSuppressor(
                                    JavaAudioDeviceModule
                                        .isBuiltInNoiseSuppressorSupported()
                                )
                                .createAudioDeviceModule()
                        webRtcPeerConnectionFactory =
                            PeerConnectionFactory.builder()
                                .setAudioDeviceModule(audioModule)
                                .createPeerConnectionFactory()
                    }
                    val factory = webRtcPeerConnectionFactory
                        ?: throw IllegalStateException(
                            "The WebRTC peer connection factory could not be created."
                        )
                    val events =
                        Channel<LiveConversationMachine.TransportEvent>(
                            Channel.BUFFERED
                        )
                    webRtcEvents = events
                    val peerConnectionObserver =
                        object : PeerConnection.Observer {
                            override fun onSignalingChange(
                                newState: PeerConnection.SignalingState
                            ) = Unit

                            override fun onIceConnectionChange(
                                newState: PeerConnection.IceConnectionState
                            ) {
                                when (newState) {
                                    PeerConnection.IceConnectionState
                                        .FAILED ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent.Failed(
                                                "The WebRTC ICE connection failed."
                                            )
                                        )
                                    PeerConnection.IceConnectionState
                                        .DISCONNECTED ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent.Closed(
                                                "The WebRTC ICE connection was lost."
                                            )
                                        )
                                    else -> Unit
                                }
                            }

                            override fun onConnectionChange(
                                newState: PeerConnection.PeerConnectionState
                            ) {
                                when (newState) {
                                    PeerConnection
                                        .PeerConnectionState.FAILED ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent.Failed(
                                                "The WebRTC peer connection failed."
                                            )
                                        )
                                    PeerConnection
                                        .PeerConnectionState
                                        .DISCONNECTED ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent.Closed(
                                                "The WebRTC peer connection was lost."
                                            )
                                        )
                                    PeerConnection
                                        .PeerConnectionState.CLOSED ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent.Closed(
                                                null
                                            )
                                        )
                                    else -> Unit
                                }
                            }

                            override fun onIceConnectionReceivingChange(
                                receiving: Boolean
                            ) = Unit

                            override fun onIceGatheringChange(
                                newState: PeerConnection.IceGatheringState
                            ) {
                                if (newState ==
                                    PeerConnection.IceGatheringState
                                        .COMPLETE
                                ) {
                                    webRtcGatheringDeferred
                                        ?.complete(Unit)
                                }
                            }

                            override fun onIceCandidate(
                                candidate: IceCandidate
                            ) = Unit

                            override fun onIceCandidatesRemoved(
                                candidates: Array<out IceCandidate>
                            ) = Unit

                            override fun onAddStream(
                                stream: MediaStream
                            ) = Unit

                            override fun onRemoveStream(
                                stream: MediaStream
                            ) = Unit

                            override fun onDataChannel(
                                channel: DataChannel
                            ) {
                                channel.registerObserver(
                                    object : DataChannel.Observer {
                                        override fun onBufferedAmountChange(
                                            previousAmount: Long
                                        ) = Unit

                                        override fun onStateChange() {
                                            when (channel.state()) {
                                                DataChannel.State.OPEN ->
                                                    events.trySend(
                                                        LiveConversationMachine
                                                            .TransportEvent
                                                            .Opened
                                                    )
                                                DataChannel.State.CLOSED ->
                                                    events.trySend(
                                                        LiveConversationMachine
                                                            .TransportEvent
                                                            .Closed(
                                                                null
                                                            )
                                                    )
                                                else -> Unit
                                            }
                                        }

                                        override fun onMessage(
                                            buffer: DataChannel.Buffer
                                        ) {
                                            val bytes = ByteArray(
                                                buffer.data.remaining()
                                            )
                                            buffer.data.duplicate()
                                                .get(bytes)
                                            events.trySend(
                                                LiveConversationMachine
                                                    .TransportEvent
                                                    .Message(bytes)
                                            )
                                        }
                                    }
                                )
                            }

                            override fun onRenegotiationNeeded() =
                                Unit

                            override fun onAddTrack(
                                receiver: RtpReceiver,
                                mediaStreams: Array<out MediaStream>
                            ) = Unit

                            override fun onTrack(
                                transceiver: RtpTransceiver
                            ) {
                                val track =
                                    transceiver.receiver.track()
                                if (track is AudioTrack) {
                                    webRtcRemoteAudioTrack = track
                                    track.setEnabled(true)
                                    track.setVolume(1.0)
                                    track.addSink(
                                        AudioTrackSink { buffer,
                                            bitsPerSample,
                                            sampleRate,
                                            channelCount,
                                            frameCount,
                                            absoluteCaptureTimestampMs ->
                                            if (webRtcAudioPlayoutInterrupted) {
                                                webRtcPeerConnection
                                                    ?.setAudioPlayout(
                                                        true
                                                    )
                                                webRtcAudioPlayoutInterrupted =
                                                    false
                                            }
                                            if (bitsPerSample == 16) {
                                                val bytes = ByteArray(
                                                    buffer.remaining()
                                                )
                                                buffer.duplicate()
                                                    .get(bytes)
                                                events.trySend(
                                                    LiveConversationMachine
                                                        .TransportEvent
                                                        .Message(bytes)
                                                )
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    val connection = factory.createPeerConnection(
                        PeerConnection.RTCConfiguration(
                            emptyList()
                        ).apply {
                            sdpSemantics =
                                PeerConnection.SdpSemantics
                                    .UNIFIED_PLAN
                        },
                        peerConnectionObserver
                    ) ?: throw IllegalStateException(
                        "The WebRTC peer connection could not be created."
                    )
                    webRtcPeerConnection = connection
                    val audioSource = factory.createAudioSource(
                        MediaConstraints().apply {
                            mandatory.add(
                                MediaConstraints.KeyValuePair(
                                    "googEchoCancellation",
                                    "true"
                                )
                            )
                            mandatory.add(
                                MediaConstraints.KeyValuePair(
                                    "googNoiseSuppression",
                                    "true"
                                )
                            )
                            mandatory.add(
                                MediaConstraints.KeyValuePair(
                                    "googAutoGainControl",
                                    "true"
                                )
                            )
                        }
                    )
                    webRtcAudioSource = audioSource
                    val audioTrack = factory.createAudioTrack(
                        "agent-please-audio",
                        audioSource
                    )
                    webRtcAudioTrack = audioTrack
                    connection.addTransceiver(
                        audioTrack,
                        RtpTransceiver.RtpTransceiverInit(
                            RtpTransceiver.RtpTransceiverDirection
                                .SEND_RECV,
                            listOf("agent-please")
                        )
                    )
                    val dataChannel = connection.createDataChannel(
                        "oai-events",
                        DataChannel.Init().apply {
                            ordered = true
                            protocol = "oai-events"
                        }
                    )
                    webRtcDataChannel = dataChannel
                    dataChannel.registerObserver(
                        object : DataChannel.Observer {
                            override fun onBufferedAmountChange(
                                previousAmount: Long
                            ) = Unit

                            override fun onStateChange() {
                                when (dataChannel.state()) {
                                    DataChannel.State.OPEN ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Opened
                                        )
                                    DataChannel.State.CLOSED ->
                                        events.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Closed(null)
                                        )
                                    else -> Unit
                                }
                            }

                            override fun onMessage(
                                buffer: DataChannel.Buffer
                            ) {
                                val bytes =
                                    ByteArray(
                                        buffer.data.remaining()
                                    )
                                buffer.data.duplicate().get(bytes)
                                events.trySend(
                                    LiveConversationMachine
                                        .TransportEvent
                                        .Message(bytes)
                                )
                            }
                        }
                    )
                    val gathering = CompletableDeferred<Unit>()
                    webRtcGatheringDeferred = gathering
                    val offer = CompletableDeferred<
                        SessionDescription>()
                    connection.createOffer(
                        object : SdpObserver {
                            override fun onCreateSuccess(
                                description: SessionDescription
                            ) {
                                offer.complete(description)
                            }

                            override fun onCreateFailure(
                                error: String
                            ) {
                                offer.completeExceptionally(
                                    IllegalStateException(error)
                                )
                            }

                            override fun onSetSuccess() = Unit

                            override fun onSetFailure(
                                error: String
                            ) = Unit
                        },
                        MediaConstraints()
                    )
                    val offerDescription = offer.await()
                    val localDescription =
                        CompletableDeferred<Unit>()
                    connection.setLocalDescription(
                        object : SdpObserver {
                            override fun onCreateSuccess(
                                description: SessionDescription
                            ) = Unit

                            override fun onCreateFailure(
                                error: String
                            ) = Unit

                            override fun onSetSuccess() {
                                localDescription.complete(Unit)
                            }

                            override fun onSetFailure(
                                error: String
                            ) {
                                localDescription
                                    .completeExceptionally(
                                        IllegalStateException(error)
                                    )
                            }
                        },
                        offerDescription
                    )
                    localDescription.await()
                    if (connection.iceGatheringState() !=
                        PeerConnection.IceGatheringState.COMPLETE
                    ) {
                        kotlinx.coroutines.withTimeout(15_000) {
                            gathering.await()
                        }
                    }
                    val sdp =
                        connection.localDescription?.description
                            ?: offerDescription.description
                    webRtcPreparedSdp = sdp
                    sdp
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Throwable) {
                    if (transportPreference ==
                        LiveTransportPreference.WebRtc
                    ) {
                        throw error
                    }
                    null
                }
            }
            val request = LiveSessionRequest(
                sdpOffer = offer,
                excludedProviders = excludedProviders
                    .sortedBy { it.value }
                    .ifEmpty { null },
                context = sessionContext
            )
            when (
                val result = TransitionTransportMachine.perform(
                    TransitionTransportMachine.Request.User(
                        userId = userId,
                        transition =
                            UserTransition.LiveSessionRequested(request)
                    ),
                    transport
                )
            ) {
                is UserTransitionResult.LiveSessionCreated ->
                    result.session
                else ->
                    throw AgentPleaseApiError(
                        statusCode = 200,
                        body = result.toString(),
                        message =
                            "Unexpected live session response."
                    )
            }
        },
        openTransport = { session ->
            val descriptor = session.transport.actualInstance
            if (descriptor !is LiveWebRtcTransport) {
                webRtcDataChannel?.let { channel ->
                    try {
                        channel.unregisterObserver()
                    } catch (_: Throwable) {
                    }
                    try {
                        channel.close()
                    } catch (_: Throwable) {
                    }
                    try {
                        channel.dispose()
                    } catch (_: Throwable) {
                    }
                }
                webRtcRemoteAudioTrack?.let { track ->
                    try {
                        track.dispose()
                    } catch (_: Throwable) {
                    }
                }
                webRtcAudioTrack?.let { track ->
                    try {
                        track.dispose()
                    } catch (_: Throwable) {
                    }
                }
                webRtcAudioSource?.let { source ->
                    try {
                        source.dispose()
                    } catch (_: Throwable) {
                    }
                }
                webRtcPeerConnection?.let { connection ->
                    try {
                        connection.close()
                    } catch (_: Throwable) {
                    }
                    try {
                        connection.dispose()
                    } catch (_: Throwable) {
                    }
                }
                webRtcEvents?.close()
                webRtcDataChannel = null
                webRtcRemoteAudioTrack = null
                webRtcAudioTrack = null
                webRtcAudioSource = null
                webRtcPeerConnection = null
                webRtcEvents = null
                webRtcPreparedSdp = null
            }
            val connection = when (descriptor) {
                is LiveRelayWebSocketTransport ->
                    object : LiveConversationMachine.Transport {
                        override val provider: LiveProvider =
                            session.provider
                        override val usesPcmAudio: Boolean = true

                        private val eventChannel =
                            Channel<
                                LiveConversationMachine
                                    .TransportEvent>(
                                Channel.BUFFERED
                            )
                        override val events =
                            eventChannel.receiveAsFlow()

                        private val client =
                            okHttpClient.newBuilder()
                                .readTimeout(
                                    0,
                                    TimeUnit.MILLISECONDS
                                )
                                .build()

                        private var webSocket: WebSocket? = null

                        override suspend fun connect() {
                            if (webSocket != null) return
                            val request =
                                Request.Builder()
                                    .url(descriptor.url)
                                    .build()
                            webSocket = client.newWebSocket(
                                request,
                                object : WebSocketListener() {
                                    override fun onOpen(
                                        webSocket: WebSocket,
                                        response: Response
                                    ) {
                                        eventChannel.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Opened
                                        )
                                    }

                                    override fun onMessage(
                                        webSocket: WebSocket,
                                        text: String
                                    ) {
                                        eventChannel.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Message(
                                                    text
                                                        .encodeToByteArray()
                                                )
                                        )
                                    }

                                    override fun onMessage(
                                        webSocket: WebSocket,
                                        bytes: ByteString
                                    ) {
                                        eventChannel.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Message(
                                                    bytes
                                                        .toByteArray()
                                                )
                                        )
                                    }

                                    override fun onClosing(
                                        webSocket: WebSocket,
                                        code: Int,
                                        reason: String
                                    ) {
                                        webSocket.close(
                                            code,
                                            reason
                                        )
                                    }

                                    override fun onClosed(
                                        webSocket: WebSocket,
                                        code: Int,
                                        reason: String
                                    ) {
                                        eventChannel.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Closed(reason)
                                        )
                                    }

                                    override fun onFailure(
                                        webSocket: WebSocket,
                                        t: Throwable,
                                        response: Response?
                                    ) {
                                        eventChannel.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Failed(
                                                message = t.message,
                                                statusCode =
                                                    response?.code
                                            )
                                        )
                                    }
                                }
                            )
                        }

                        override fun sendAudio(
                            pcm16: ByteArray
                        ) {
                            val audio =
                                Base64.getEncoder()
                                    .encodeToString(pcm16)
                            webSocket?.send(
                                """
                                {
                                  "type": "input_audio",
                                  "audio": "$audio"
                                }
                                """.trimIndent()
                            )
                        }

                        override fun sendVideo(
                            jpeg: ByteArray,
                            mimeType: String
                        ) {
                            val video =
                                Base64.getEncoder()
                                    .encodeToString(jpeg)
                            val encodedMimeType =
                                JsonPrimitive(mimeType).toString()
                            webSocket?.send(
                                """
                                {
                                  "type": "input_video",
                                  "video": "$video",
                                  "mimeType": $encodedMimeType
                                }
                                """.trimIndent()
                            )
                        }

                        override fun sendText(text: String) {
                            val content =
                                JsonPrimitive(text).toString()
                            webSocket?.send(
                                """
                                {
                                  "type": "input_text",
                                  "text": $content
                                }
                                """.trimIndent()
                            )
                        }

                        override fun sendToolResponse(
                            response: LiveToolResponse
                        ) {
                            val name =
                                JsonPrimitive(response.name).toString()
                            val callId =
                                JsonPrimitive(response.callId).toString()
                            webSocket?.send(
                                """
                                {
                                  "type": "tool_response",
                                  "name": $name,
                                  "callId": $callId,
                                  "response": ${response.responseJson}
                                }
                                """.trimIndent()
                            )
                        }

                        override suspend fun interrupt() {
                            webSocket?.send(
                                """{"type":"interrupt"}"""
                            )
                        }

                        override suspend fun end() {
                            webSocket?.send(
                                """{"type":"end"}"""
                            )
                            webSocket?.close(1000, "end")
                        }

                        override fun close() {
                            webSocket?.cancel()
                            webSocket = null
                            eventChannel.close()
                        }
                    }
                is LiveAwsWebSocketTransport -> {
                    val eventChannel =
                        Channel<
                            LiveConversationMachine
                                .TransportEvent>(
                            Channel.BUFFERED
                        )
                    val outbound =
                        Channel<OutboundAwsEvent>(
                            Channel.BUFFERED
                        )
                    val input =
                        Channel<
                            InvokeModelWithBidirectionalStreamInput>(
                            Channel.BUFFERED
                        )
                    var streamJob: Job? = null
                    var outboundJob: Job? = null
                    var bedrockClient:
                        BedrockRuntimeClient? = null

                    object : LiveConversationMachine.Transport {
                        override val provider: LiveProvider =
                            session.provider
                        override val usesPcmAudio: Boolean = true
                        override val events =
                            eventChannel.receiveAsFlow()

                        override suspend fun connect() {
                            if (streamJob != null) return
                            streamJob = scope.launch {
                                try {
                                    outboundJob = scope.launch {
                                        var started = false
                                        for (event in outbound) {
                                            when (event) {
                                                is OutboundAwsEvent
                                                    .Audio -> {
                                                    if (!started) {
                                                        val sessionStart =
                                                            """
                                                            {
                                                              "event": {
                                                                "sessionStart": {
                                                                  "inferenceConfiguration": {
                                                                    "maxTokens": 1024,
                                                                    "topP": 0.9,
                                                                    "temperature": 0.7
                                                                  },
                                                                  "turnDetectionConfiguration": {
                                                                    "endpointingSensitivity": "HIGH"
                                                                  }
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            sessionStart
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                sessionStart
                                                            )
                                                        val promptStart =
                                                            awsPromptStartJson
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            promptStart
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                promptStart
                                                            )
                                                        val systemInstructions =
                                                            descriptor
                                                                .systemInstructions
                                                                ?.takeIf {
                                                                    it.isNotBlank()
                                                                }
                                                                ?: "You are a helpful assistant. If you do not know an answer or need current information, use the available web_search tool before answering. Do not guess; if the search results do not support an answer, say you do not know."
                                                        val systemContent =
                                                            JsonPrimitive(
                                                                systemInstructions
                                                            ).toString()
                                                        val systemContentStart =
                                                            """
                                                            {
                                                              "event": {
                                                                "contentStart": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "system",
                                                                  "type": "TEXT",
                                                                  "role": "SYSTEM",
                                                                  "interactive": false,
                                                                  "textInputConfiguration": {
                                                                    "mediaType": "text/plain"
                                                                  }
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            systemContentStart
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                systemContentStart
                                                            )
                                                        val systemTextInput =
                                                            """
                                                            {
                                                              "event": {
                                                                "textInput": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "system",
                                                                  "content": $systemContent
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            systemTextInput
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                systemTextInput
                                                            )
                                                        val systemContentEnd =
                                                            """
                                                            {
                                                              "event": {
                                                                "contentEnd": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "system"
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            systemContentEnd
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                systemContentEnd
                                                            )
                                                        val audioContentStart =
                                                            """
                                                            {
                                                              "event": {
                                                                "contentStart": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "audio",
                                                                  "type": "AUDIO",
                                                                  "role": "USER",
                                                                  "interactive": true,
                                                                  "audioInputConfiguration": {
                                                                    "mediaType": "audio/lpcm",
                                                                    "sampleRateHertz": 16000,
                                                                    "sampleSizeBits": 16,
                                                                    "channelCount": 1,
                                                                    "encoding": "base64",
                                                                    "audioType": "SPEECH"
                                                                  }
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        awsInputObserver
                                                            ?.invoke(
                                                                audioContentStart
                                                            )
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            audioContentStart
                                                                    }
                                                                )
                                                        )
                                                        started =
                                                            true
                                                    }
                                                    val inputSampleCount =
                                                        event.pcm16
                                                            .size / 2
                                                    val outputSampleCount =
                                                        (inputSampleCount
                                                            .toLong() *
                                                            16_000 /
                                                            24_000)
                                                            .toInt()
                                                    val resampled =
                                                        ByteArray(
                                                            outputSampleCount *
                                                                2
                                                        )
                                                    for (outputIndex in
                                                        0 until
                                                        outputSampleCount
                                                    ) {
                                                        val sourcePosition =
                                                            outputIndex
                                                                .toDouble() *
                                                                24_000 /
                                                                16_000
                                                        val lowerIndex =
                                                            floor(
                                                                sourcePosition
                                                            ).toInt()
                                                                .coerceIn(
                                                                    0,
                                                                    inputSampleCount -
                                                                        1
                                                                )
                                                        val upperIndex =
                                                            (lowerIndex +
                                                                1)
                                                                .coerceAtMost(
                                                                    inputSampleCount -
                                                                        1
                                                                )
                                                        val fraction =
                                                            sourcePosition -
                                                                lowerIndex
                                                        val lowerSample =
                                                            (
                                                                (
                                                                    event
                                                                        .pcm16[
                                                                        lowerIndex *
                                                                            2
                                                                    ].toInt() and
                                                                        0xFF
                                                                    ) or
                                                                    (
                                                                        event
                                                                            .pcm16[
                                                                            lowerIndex *
                                                                                2 +
                                                                                1
                                                                        ].toInt() shl
                                                                            8
                                                                    )
                                                                ).toShort()
                                                                .toInt()
                                                        val upperSample =
                                                            (
                                                                (
                                                                    event
                                                                        .pcm16[
                                                                        upperIndex *
                                                                            2
                                                                    ].toInt() and
                                                                        0xFF
                                                                    ) or
                                                                    (
                                                                        event
                                                                            .pcm16[
                                                                            upperIndex *
                                                                                2 +
                                                                                1
                                                                        ].toInt() shl
                                                                            8
                                                                    )
                                                                ).toShort()
                                                                .toInt()
                                                        val sample =
                                                            (
                                                                lowerSample +
                                                                    (
                                                                        upperSample -
                                                                            lowerSample
                                                                        ) *
                                                                    fraction
                                                                ).roundToInt()
                                                                .coerceIn(
                                                                    Short
                                                                        .MIN_VALUE
                                                                        .toInt(),
                                                                    Short
                                                                        .MAX_VALUE
                                                                        .toInt()
                                                                )
                                                        resampled[
                                                            outputIndex *
                                                                2
                                                        ] =
                                                            sample
                                                                .toByte()
                                                        resampled[
                                                            outputIndex *
                                                                2 + 1
                                                        ] =
                                                            (sample shr
                                                                8)
                                                                .toByte()
                                                    }
                                                    val content =
                                                        Base64
                                                            .getEncoder()
                                                            .encodeToString(
                                                                resampled
                                                            )
                                                    val audioInput =
                                                        """
                                                        {
                                                          "event": {
                                                            "audioInput": {
                                                              "promptName": "prompt",
                                                              "contentName": "audio",
                                                              "content": "$content"
                                                            }
                                                          }
                                                        }
                                                        """.trimIndent()
                                                            .encodeToByteArray()
                                                    awsInputObserver
                                                        ?.invoke(audioInput)
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        audioInput
                                                                }
                                                            )
                                                    )
                                                }
                                                is OutboundAwsEvent
                                                    .Text -> {
                                                    if (!started) {
                                                        val sessionStart =
                                                            """
                                                            {
                                                              "event": {
                                                                "sessionStart": {
                                                                  "inferenceConfiguration": {
                                                                    "maxTokens": 1024,
                                                                    "topP": 0.9,
                                                                    "temperature": 0.7
                                                                  },
                                                                  "turnDetectionConfiguration": {
                                                                    "endpointingSensitivity": "HIGH"
                                                                  }
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            sessionStart
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                sessionStart
                                                            )
                                                        val promptStart =
                                                            awsPromptStartJson
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            promptStart
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                promptStart
                                                            )
                                                        val systemInstructions =
                                                            descriptor
                                                                .systemInstructions
                                                                ?.takeIf {
                                                                    it.isNotBlank()
                                                                }
                                                                ?: "You are a helpful assistant. If you do not know an answer or need current information, use the available web_search tool before answering. Do not guess; if the search results do not support an answer, say you do not know."
                                                        val systemContent =
                                                            JsonPrimitive(
                                                                systemInstructions
                                                            ).toString()
                                                        val systemContentStart =
                                                            """
                                                            {
                                                              "event": {
                                                                "contentStart": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "system",
                                                                  "type": "TEXT",
                                                                  "role": "SYSTEM",
                                                                  "interactive": false,
                                                                  "textInputConfiguration": {
                                                                    "mediaType": "text/plain"
                                                                  }
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            systemContentStart
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                systemContentStart
                                                            )
                                                        val systemTextInput =
                                                            """
                                                            {
                                                              "event": {
                                                                "textInput": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "system",
                                                                  "content": $systemContent
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            systemTextInput
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                systemTextInput
                                                            )
                                                        val systemContentEnd =
                                                            """
                                                            {
                                                              "event": {
                                                                "contentEnd": {
                                                                  "promptName": "prompt",
                                                                  "contentName": "system"
                                                                }
                                                              }
                                                            }
                                                            """.trimIndent()
                                                                .encodeToByteArray()
                                                        input.send(
                                                            InvokeModelWithBidirectionalStreamInput
                                                                .Chunk(
                                                                    BidirectionalInputPayloadPart {
                                                                        bytes =
                                                                            systemContentEnd
                                                                    }
                                                                )
                                                        )
                                                        awsInputObserver
                                                            ?.invoke(
                                                                systemContentEnd
                                                            )
                                                        started =
                                                            true
                                                    }
                                                    val textContentStart =
                                                        """
                                                        {
                                                          "event": {
                                                            "contentStart": {
                                                              "promptName": "prompt",
                                                              "contentName": "text",
                                                              "type": "TEXT",
                                                              "role": "USER",
                                                              "interactive": true,
                                                              "textInputConfiguration": {
                                                                "mediaType": "text/plain"
                                                              }
                                                            }
                                                          }
                                                        }
                                                        """.trimIndent()
                                                            .encodeToByteArray()
                                                    awsInputObserver
                                                        ?.invoke(
                                                            textContentStart
                                                        )
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        textContentStart
                                                                }
                                                            )
                                                    )
                                                    val content =
                                                        JsonPrimitive(
                                                            event.text
                                                        ).toString()
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        """
                                                                        {
                                                                          "event": {
                                                                            "textInput": {
                                                                              "promptName": "prompt",
                                                                              "contentName": "text",
                                                                              "content": $content
                                                                            }
                                                                          }
                                                                        }
                                                                        """.trimIndent()
                                                                            .encodeToByteArray()
                                                                }
                                                            )
                                                    )
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        """
                                                                        {
                                                                          "event": {
                                                                            "contentEnd": {
                                                                              "promptName": "prompt",
                                                                              "contentName": "text"
                                                                            }
                                                                          }
                                                                        }
                                                                        """.trimIndent()
                                                                            .encodeToByteArray()
                                                                }
                                                            )
                                                    )
                                                }
                                                is OutboundAwsEvent
                                                    .ToolResponse -> {
                                                    val contentName =
                                                        JsonPrimitive(
                                                            event.response
                                                                .contentId
                                                                ?: event.response
                                                                    .callId
                                                        ).toString()
                                                    val toolUseId =
                                                        JsonPrimitive(
                                                            event.response
                                                                .callId
                                                        ).toString()
                                                    val content =
                                                        JsonPrimitive(
                                                            event.response
                                                                .responseJson
                                                        ).toString()
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        """
                                                                        {
                                                                          "event": {
                                                                            "toolResult": {
                                                                              "promptName": "prompt",
                                                                              "contentName": $contentName,
                                                                              "toolUseId": $toolUseId,
                                                                              "content": $content
                                                                            }
                                                                          }
                                                                        }
                                                                        """.trimIndent()
                                                                            .encodeToByteArray()
                                                                }
                                                            )
                                                    )
                                                }
                                                OutboundAwsEvent
                                                    .Interrupt -> Unit
                                                OutboundAwsEvent
                                                    .End -> {
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        """
                                                                        {
                                                                          "event": {
                                                                            "contentEnd": {
                                                                              "promptName": "prompt",
                                                                              "contentName": "audio"
                                                                            }
                                                                          }
                                                                        }
                                                                        """.trimIndent()
                                                                            .encodeToByteArray()
                                                                }
                                                            )
                                                    )
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        """
                                                                        {
                                                                          "event": {
                                                                            "promptEnd": {
                                                                              "promptName": "prompt"
                                                                            }
                                                                          }
                                                                        }
                                                                        """.trimIndent()
                                                                            .encodeToByteArray()
                                                                }
                                                            )
                                                    )
                                                    input.send(
                                                        InvokeModelWithBidirectionalStreamInput
                                                            .Chunk(
                                                                BidirectionalInputPayloadPart {
                                                                    bytes =
                                                                        """
                                                                        {
                                                                          "event": {
                                                                            "sessionEnd": {}
                                                                          }
                                                                        }
                                                                        """.trimIndent()
                                                                            .encodeToByteArray()
                                                                }
                                                            )
                                                    )
                                                    input.close()
                                                }
                                            }
                                        }
                                    }
                                    val client = BedrockRuntimeClient {
                                        region = descriptor.region
                                        credentialsProvider =
                                            StaticCredentialsProvider(
                                                Credentials(
                                                    accessKeyId =
                                                        descriptor
                                                            .credentials
                                                            .accessKeyId,
                                                    secretAccessKey =
                                                        descriptor
                                                            .credentials
                                                            .secretAccessKey,
                                                    sessionToken =
                                                        descriptor
                                                            .credentials
                                                            .sessionToken
                                                )
                                            )
                                        httpClient = OkHttpEngine()
                                    }
                                    bedrockClient = client
                                    client.invokeModelWithBidirectionalStream(
                                        InvokeModelWithBidirectionalStreamRequest {
                                            modelId =
                                                descriptor.modelId
                                            body =
                                                input.receiveAsFlow()
                                        }
                                    ) { response ->
                                        eventChannel.trySend(
                                            LiveConversationMachine
                                                .TransportEvent
                                                .Opened
                                        )
                                        response.body?.collect {
                                            output ->
                                            when (output) {
                                                is InvokeModelWithBidirectionalStreamOutput
                                                    .Chunk ->
                                                    output.value.bytes
                                                        ?.let {
                                                            eventChannel
                                                                .trySend(
                                                                    LiveConversationMachine
                                                                        .TransportEvent
                                                                        .Message(
                                                                            it
                                                                        )
                                                                )
                                                        }
                                                else -> Unit
                                            }
                                        }
                                    }
                                    eventChannel.trySend(
                                        LiveConversationMachine
                                            .TransportEvent
                                            .Closed(null)
                                    )
                                } catch (
                                    error: CancellationException
                                ) {
                                    throw error
                                } catch (error: Throwable) {
                                    eventChannel.trySend(
                                        LiveConversationMachine
                                            .TransportEvent
                                            .Failed(
                                            message =
                                                error.message,
                                            statusCode =
                                                if (error is
                                                    ThrottlingException
                                                ) {
                                                    429
                                                } else {
                                                    null
                                                }
                                        )
                                    )
                                } finally {
                                    outbound.close()
                                    bedrockClient?.let {
                                        it.close()
                                        input.close()
                                    }
                                }
                            }
                        }

                        override fun sendAudio(
                            pcm16: ByteArray
                        ) {
                            outbound.trySend(
                                OutboundAwsEvent.Audio(pcm16)
                            )
                        }

                        override fun sendText(text: String) {
                            outbound.trySend(
                                OutboundAwsEvent.Text(text)
                            )
                        }

                        override fun sendToolResponse(
                            response: LiveToolResponse
                        ) {
                            outbound.trySend(
                                OutboundAwsEvent.ToolResponse(response)
                            )
                        }

                        override suspend fun interrupt() {
                            outbound.trySend(
                                OutboundAwsEvent.Interrupt
                            )
                        }

                        override suspend fun end() {
                            outbound.trySend(
                                OutboundAwsEvent.End
                            )
                        }

                        override fun close() {
                            outbound.close()
                            input.close()
                            outboundJob?.cancel()
                            streamJob?.cancel()
                            bedrockClient?.close()
                            bedrockClient = null
                            eventChannel.close()
                        }
                    }
                }
                is LiveWebRtcTransport -> {
                    if (webRtcPreparedSdp == null ||
                        webRtcPeerConnection == null ||
                        webRtcDataChannel == null ||
                        webRtcEvents == null
                    ) {
                        throw IllegalStateException(
                            "The WebRTC session has no SDP offer. Start a WebRTC session so the offer is included in the session request."
                        )
                    }
                    val peerConnection =
                        webRtcPeerConnection
                            ?: throw IllegalStateException(
                                "The WebRTC peer connection is unavailable."
                            )
                    val dataChannel =
                        webRtcDataChannel
                            ?: throw IllegalStateException(
                                "The WebRTC data channel is unavailable."
                            )
                    val events =
                        webRtcEvents
                            ?: throw IllegalStateException(
                                "The WebRTC event stream is unavailable."
                            )

                    object : LiveConversationMachine.Transport {
                        override val provider: LiveProvider =
                            session.provider
                        override val usesPcmAudio: Boolean = false
                        override val events =
                            events.receiveAsFlow()

                        override suspend fun connect() {
                            val remoteDescription =
                                CompletableDeferred<Unit>()
                            peerConnection.setRemoteDescription(
                                object : SdpObserver {
                                    override fun onCreateSuccess(
                                        description: SessionDescription
                                    ) = Unit

                                    override fun onCreateFailure(
                                        error: String
                                    ) = Unit

                                    override fun onSetSuccess() {
                                        remoteDescription
                                            .complete(Unit)
                                    }

                                    override fun onSetFailure(
                                        error: String
                                    ) {
                                        remoteDescription
                                            .completeExceptionally(
                                                IllegalStateException(
                                                    error
                                                )
                                            )
                                    }
                                },
                                SessionDescription(
                                    SessionDescription.Type.ANSWER,
                                    descriptor.sdpAnswer
                                )
                            )
                            remoteDescription.await()
                            if (dataChannel.state() ==
                                DataChannel.State.OPEN
                            ) {
                                events.trySend(
                                    LiveConversationMachine
                                        .TransportEvent.Opened
                                )
                            }
                        }

                        override fun sendAudio(
                            pcm16: ByteArray
                        ) = Unit

                        override fun sendText(text: String) {
                            if (dataChannel.state() !=
                                DataChannel.State.OPEN
                            ) {
                                return
                            }
                            val content =
                                JsonPrimitive(text).toString()
                            val bytes =
                                """
                                {
                                  "type": "conversation.item.create",
                                  "item": {
                                    "type": "message",
                                    "role": "user",
                                    "content": [{"type": "input_text", "text": $content}]
                                  }
                                }
                                """.trimIndent()
                                    .encodeToByteArray()
                            dataChannel.send(
                                DataChannel.Buffer(
                                    ByteBuffer.wrap(bytes),
                                    false
                                )
                            )
                            dataChannel.send(
                                DataChannel.Buffer(
                                    ByteBuffer.wrap("""{"type":"response.create"}""".encodeToByteArray()),
                                    false
                                )
                            )
                        }

                        override fun sendToolResponse(
                            response: LiveToolResponse
                        ) {
                            if (dataChannel.state() !=
                                DataChannel.State.OPEN
                            ) {
                                return
                            }
                            val callId =
                                JsonPrimitive(response.callId).toString()
                            val output =
                                JsonPrimitive(
                                    response.responseJson
                                ).toString()
                            val outputBytes =
                                """
                                {
                                  "type": "conversation.item.create",
                                  "item": {
                                    "type": "function_call_output",
                                    "call_id": $callId,
                                    "output": $output
                                  }
                                }
                                """.trimIndent()
                                    .encodeToByteArray()
                            dataChannel.send(
                                DataChannel.Buffer(
                                    ByteBuffer.wrap(outputBytes),
                                    false
                                )
                            )
                            val responseBytes =
                                """
                                {"type":"response.create"}
                                """.trimIndent()
                                    .encodeToByteArray()
                            dataChannel.send(
                                DataChannel.Buffer(
                                    ByteBuffer.wrap(responseBytes),
                                    false
                                )
                            )
                        }

                        override suspend fun interrupt() {
                            if (dataChannel.state() ==
                                DataChannel.State.OPEN
                            ) {
                                val bytes =
                                    """{"type":"interrupt"}"""
                                        .encodeToByteArray()
                                dataChannel.send(
                                    DataChannel.Buffer(
                                        ByteBuffer.wrap(bytes),
                                        false
                                    )
                                )
                            }
                            webRtcAudioPlayoutInterrupted = true
                            peerConnection.setAudioPlayout(false)
                        }

                        override suspend fun end() {
                            if (dataChannel.state() ==
                                DataChannel.State.OPEN
                            ) {
                                val bytes =
                                    """{"type":"end"}"""
                                        .encodeToByteArray()
                                dataChannel.send(
                                    DataChannel.Buffer(
                                        ByteBuffer.wrap(bytes),
                                        false
                                    )
                                )
                            }
                            close()
                        }

                        override fun close() {
                            try {
                                dataChannel.unregisterObserver()
                            } catch (_: Throwable) {
                            }
                            try {
                                dataChannel.close()
                            } catch (_: Throwable) {
                            }
                            try {
                                dataChannel.dispose()
                            } catch (_: Throwable) {
                            }
                            webRtcRemoteAudioTrack?.let { track ->
                                try {
                                    track.dispose()
                                } catch (_: Throwable) {
                                }
                            }
                            webRtcAudioTrack?.let { track ->
                                try {
                                    track.dispose()
                                } catch (_: Throwable) {
                                }
                            }
                            webRtcAudioSource?.let { source ->
                                try {
                                    source.dispose()
                                } catch (_: Throwable) {
                                }
                            }
                            try {
                                peerConnection.close()
                            } catch (_: Throwable) {
                            }
                            try {
                                peerConnection.dispose()
                            } catch (_: Throwable) {
                            }
                            events.close()
                            webRtcRemoteAudioTrack = null
                            webRtcAudioTrack = null
                            webRtcAudioSource = null
                            webRtcDataChannel = null
                            webRtcPeerConnection = null
                            webRtcEvents = null
                            webRtcPreparedSdp = null
                        }
                    }
                }
                else ->
                    throw AgentPleaseApiError(
                        statusCode = 200,
                        body = session.transport.toString(),
                        message =
                            "The server returned an unsupported live transport."
                    )
            }
            activeConnection = connection
            connection
        },
        microphoneAudio = {
            if (activeConnection?.usesPcmAudio == false) {
                emptyFlow()
            } else {
                audioIo.value.start()
                audioIo.value.microphoneChunks()
            }
        },
        playAudio = { pcm16 ->
            if (activeConnection?.usesPcmAudio != false) {
                audioIo.value.start()
                audioIo.value.play(pcm16)
            }
        },
        stopAudio = { audioIo.value.stop() },
        flushPlayback = { audioIo.value.flushPlayback() },
        saveConversation = { conversation ->
            withContext(Dispatchers.IO) {
                conversationStore()?.save(conversation)
            }
        },
        startBackgroundAudio = {
            LiveConversationService.start(context)
        },
        stopBackgroundAudio = {
            LiveConversationService.stop(context)
        },
        updateBackgroundAudio = { status, isMuted ->
            LiveConversationService.update(context, status, isMuted)
        }
    )
}

internal enum class LiveConversationServiceAction {
    ToggleMute,
    End
}

internal class LiveConversationService : Service() {
    private var mediaSession: MediaSession? = null
    private val actionReceiver =
        object : BroadcastReceiver() {
            override fun onReceive(
                context: Context?,
                intent: Intent?
            ) {
                dispatchAction(intent?.action)
            }
        }

    override fun onCreate() {
        super.onCreate()
        instance = this
        ContextCompat.registerReceiver(
            this,
            actionReceiver,
            IntentFilter().apply {
                addAction(ACTION_TOGGLE_MUTE)
                addAction(ACTION_END)
            },
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        val session = MediaSession(this, "AgentPleaseLive")
        session.setCallback(
            object : MediaSession.Callback() {
                override fun onCustomAction(
                    action: String,
                    extras: Bundle?
                ) {
                    dispatchAction(action)
                }

                override fun onStop() {
                    dispatchAction(ACTION_END)
                }
            }
        )
        session.isActive = true
        mediaSession = session
    }

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int
    ): Int {
        val notificationManager =
            getSystemService(NotificationManager::class.java)
        val channel =
            NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "Live conversation",
                NotificationManager.IMPORTANCE_LOW
            )
        notificationManager.createNotificationChannel(channel)
        val foregroundServiceType =
            when {
                Build.VERSION.SDK_INT >=
                    Build.VERSION_CODES.R ->
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                Build.VERSION.SDK_INT >=
                    Build.VERSION_CODES.Q ->
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                else -> 0
            }
        ServiceCompat.startForeground(
            this,
            NOTIFICATION_ID,
            buildNotification(),
            foregroundServiceType
        )
        running.value = true
        refreshMediaSession()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running.value = false
        instance = null
        unregisterReceiver(actionReceiver)
        mediaSession?.setActive(false)
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun buildNotification(): Notification {
        val contentIntent =
            PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE
            )
        val style =
            Notification.MediaStyle()
                .setShowActionsInCompactView(0, 1)
        mediaSession?.let { style.setMediaSession(it.sessionToken) }
        return Notification.Builder(this, NOTIFICATION_CHANNEL_ID)
            .setContentTitle(
                if (notificationMuted) {
                    "Agent P is muted"
                } else {
                    "Agent P is in a live conversation"
                }
            )
            .setContentText(notificationStatus)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setStyle(style)
            .addAction(
                notificationAction(
                    action = ACTION_TOGGLE_MUTE,
                    title = if (notificationMuted) "Unmute" else "Mute",
                    icon = android.R.drawable.ic_btn_speak_now,
                    requestCode = REQUEST_TOGGLE_MUTE
                )
            )
            .addAction(
                notificationAction(
                    action = ACTION_END,
                    title = "End",
                    icon = android.R.drawable.ic_menu_close_clear_cancel,
                    requestCode = REQUEST_END
                )
            )
            .build()
    }

    private fun notificationAction(
        action: String,
        title: String,
        icon: Int,
        requestCode: Int
    ): Notification.Action {
        val intent =
            Intent(action).setPackage(packageName)
        val pendingIntent =
            PendingIntent.getBroadcast(
                this,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE
            )
        return Notification.Action.Builder(
            Icon.createWithResource(this, icon),
            title,
            pendingIntent
        ).build()
    }

    private fun refreshMediaSession() {
        val session = mediaSession ?: return
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(PlaybackState.ACTION_STOP)
                .addCustomAction(
                    PlaybackState.CustomAction.Builder(
                        ACTION_TOGGLE_MUTE,
                        if (notificationMuted) "Unmute" else "Mute",
                        android.R.drawable.ic_btn_speak_now
                    ).build()
                )
                .setState(
                    PlaybackState.STATE_PLAYING,
                    PlaybackState.PLAYBACK_POSITION_UNKNOWN,
                    1f
                )
                .build()
        )
        session.setMetadata(
            MediaMetadata.Builder()
                .putString(
                    MediaMetadata.METADATA_KEY_TITLE,
                    "Agent P is in a live conversation"
                )
                .putString(
                    MediaMetadata.METADATA_KEY_ARTIST,
                    notificationStatus
                )
                .build()
        )
    }

    companion object {
        private const val NOTIFICATION_CHANNEL_ID =
            "agent_please_live_conversation"
        private const val NOTIFICATION_ID = 4103
        private const val REQUEST_TOGGLE_MUTE = 4104
        private const val REQUEST_END = 4105
        internal const val ACTION_TOGGLE_MUTE =
            "com.atmzaiinformationtechnologyltd.agentplease.action.TOGGLE_MUTE"
        internal const val ACTION_END =
            "com.atmzaiinformationtechnologyltd.agentplease.action.END"

        private val actionFlow =
            MutableSharedFlow<LiveConversationServiceAction>(
                extraBufferCapacity = 1
            )
        val actions: SharedFlow<LiveConversationServiceAction> =
            actionFlow.asSharedFlow()
        val running = MutableStateFlow(false)
        private var instance: LiveConversationService? = null
        private var notificationStatus = "Starting…"
        private var notificationMuted = false

        internal fun dispatchAction(action: String?) {
            when (action) {
                ACTION_TOGGLE_MUTE ->
                    actionFlow.tryEmit(
                        LiveConversationServiceAction.ToggleMute
                    )
                ACTION_END -> {
                    actionFlow.tryEmit(
                        LiveConversationServiceAction.End
                    )
                    instance?.stopSelf()
                }
            }
        }

        fun update(
            context: Context,
            status: String,
            isMuted: Boolean
        ) {
            notificationStatus = status
            notificationMuted = isMuted
            if (!running.value) return
            val service = instance ?: return
            service.refreshMediaSession()
            try {
                service.startForeground(
                    NOTIFICATION_ID,
                    service.buildNotification()
                )
            } catch (_: RuntimeException) {
            }
        }

        fun start(context: Context) {
            val applicationContext = context.applicationContext
            val intent =
                Intent(
                    applicationContext,
                    LiveConversationService::class.java
                )
            try {
                ContextCompat.startForegroundService(
                    applicationContext,
                    intent
                )
            } catch (error: RuntimeException) {
                if (
                    Build.VERSION.SDK_INT <
                    Build.VERSION_CODES.S ||
                    error !is
                    ForegroundServiceStartNotAllowedException
                ) {
                    throw error
                }
                // ! Android 12+ rejects FGS starts from the background;
                // conversations always begin in the foreground.
            }
        }

        fun stop(context: Context) {
            val applicationContext = context.applicationContext
            applicationContext.stopService(
                Intent(
                    applicationContext,
                    LiveConversationService::class.java
                )
            )
        }
    }
}

private class LiveAudioIo(context: Context) {
    private val applicationContext = context.applicationContext
    private val audioManager =
        applicationContext.getSystemService(AudioManager::class.java)

    private val lock = Any()

    private var audioTrack: AndroidAudioTrack? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var previousAudioMode: Int? = null
    private var routeReceiver: BroadcastReceiver? = null
    private var deviceCallback: AudioDeviceCallback? = null

    private val focusChangeListener =
        AudioManager.OnAudioFocusChangeListener { change ->
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK ->
                    flushPlayback()
                else -> Unit
            }
        }

    fun microphoneChunks(): Flow<ByteArray> = flow {
        if (ContextCompat.checkSelfPermission(
                applicationContext,
                Manifest.permission.RECORD_AUDIO
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException(
                "Microphone permission is required for a live conversation."
            )
        }
        val minimumBufferSize = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minimumBufferSize < 0) {
            throw IllegalStateException(
                "The microphone buffer could not be configured."
            )
        }
        val bufferSize = maxOf(minimumBufferSize, FRAME_BYTES)
        val recorder = AudioRecord.Builder()
            .setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            )
            .setBufferSizeInBytes(bufferSize)
            .build()
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            throw IllegalStateException(
                "The microphone could not be initialized."
            )
        }
        val echoCanceler =
            if (AcousticEchoCanceler.isAvailable()) {
                AcousticEchoCanceler.create(recorder.audioSessionId)
                    ?.apply { enabled = true }
            } else {
                null
            }
        val noiseSuppressor =
            if (NoiseSuppressor.isAvailable()) {
                NoiseSuppressor.create(recorder.audioSessionId)
                    ?.apply { enabled = true }
            } else {
                null
            }
        try {
            recorder.startRecording()
            val buffer = ByteArray(FRAME_BYTES)
            while (true) {
                currentCoroutineContext().ensureActive()
                val count = recorder.read(buffer, 0, buffer.size)
                when {
                    count > 0 -> emit(buffer.copyOf(count))
                    count < 0 ->
                        throw IllegalStateException(
                            "Microphone read failed with code $count."
                        )
                }
            }
        } finally {
            try {
                recorder.stop()
            } catch (_: Throwable) {
            }
            echoCanceler?.release()
            noiseSuppressor?.release()
            recorder.release()
        }
    }.flowOn(Dispatchers.IO)

    suspend fun play(pcm16: ByteArray) {
        withContext(Dispatchers.IO) {
            val track = synchronized(lock) { ensureAudioTrack() }
            if (track.playState != AndroidAudioTrack.PLAYSTATE_PLAYING) {
                track.play()
            }
            var offset = 0
            while (offset < pcm16.size) {
                val written = track.write(
                    pcm16,
                    offset,
                    pcm16.size - offset,
                    AndroidAudioTrack.WRITE_BLOCKING
                )
                if (written < 0) {
                    throw IllegalStateException(
                        "Audio playback failed with code $written."
                    )
                }
                offset += written
            }
        }
    }

    fun flushPlayback() {
        synchronized(lock) {
            audioTrack?.let {
                try {
                    it.pause()
                } catch (_: Throwable) {
                }
                try {
                    it.flush()
                } catch (_: Throwable) {
                }
            }
        }
    }

    fun start() {
        synchronized(lock) {
            if (audioFocusRequest != null) return
            previousAudioMode = audioManager.mode
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            setSpeakerRoute(!hasExternalAudioDevice())
            val request = AudioFocusRequest.Builder(
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
            )
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setWillPauseWhenDucked(false)
                .setOnAudioFocusChangeListener(focusChangeListener)
                .build()
            audioFocusRequest = request
            audioManager.requestAudioFocus(request)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val callback = object : AudioDeviceCallback() {
                    override fun onAudioDevicesAdded(
                        addedDevices: Array<out AudioDeviceInfo>
                    ) {
                        setSpeakerRoute(!hasExternalAudioDevice())
                    }

                    override fun onAudioDevicesRemoved(
                        removedDevices: Array<out AudioDeviceInfo>
                    ) {
                        setSpeakerRoute(!hasExternalAudioDevice())
                    }
                }
                deviceCallback = callback
                audioManager.registerAudioDeviceCallback(callback, null)
            } else {
                val receiver = object : BroadcastReceiver() {
                    override fun onReceive(
                        context: Context,
                        intent: Intent
                    ) {
                        setSpeakerRoute(!hasExternalAudioDevice())
                    }
                }
                routeReceiver = receiver
                ContextCompat.registerReceiver(
                    applicationContext,
                    receiver,
                    IntentFilter(AudioManager.ACTION_HEADSET_PLUG)
                        .apply {
                            addAction(
                                AudioManager.ACTION_AUDIO_BECOMING_NOISY
                            )
                        },
                    ContextCompat.RECEIVER_NOT_EXPORTED
                )
            }
        }
    }

    fun stop() {
        synchronized(lock) {
            audioTrack?.let {
                try {
                    it.pause()
                } catch (_: Throwable) {
                }
                try {
                    it.flush()
                } catch (_: Throwable) {
                }
                try {
                    it.release()
                } catch (_: Throwable) {
                }
            }
            audioTrack = null
        }
        releaseAudioRoute()
    }

    private fun ensureAudioTrack(): AndroidAudioTrack {
        audioTrack?.let { return it }
        val minimumBufferSize = AndroidAudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minimumBufferSize < 0) {
            throw IllegalStateException(
                "The audio track buffer could not be configured."
            )
        }
        val track = AndroidAudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            )
            .setBufferSizeInBytes(
                maxOf(minimumBufferSize, FRAME_BYTES * 4)
            )
            .setTransferMode(AndroidAudioTrack.MODE_STREAM)
            .build()
        audioTrack = track
        return track
    }

    private fun releaseAudioRoute() {
        synchronized(lock) {
            audioFocusRequest?.let(audioManager::abandonAudioFocusRequest)
            audioFocusRequest = null
            previousAudioMode?.let { audioManager.mode = it }
            previousAudioMode = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                deviceCallback?.let(
                    audioManager::unregisterAudioDeviceCallback
                )
                deviceCallback = null
                audioManager.clearCommunicationDevice()
            } else {
                routeReceiver?.let { receiver ->
                    try {
                        applicationContext.unregisterReceiver(receiver)
                    } catch (_: Throwable) {
                    }
                }
                routeReceiver = null
                setSpeakerRoute(false)
            }
        }
    }

    private fun hasExternalAudioDevice(): Boolean =
        audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .any { device ->
                when (device.type) {
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                    AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                    AudioDeviceInfo.TYPE_USB_DEVICE -> true
                    else -> false
                }
            }

    private fun setSpeakerRoute(enabled: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (enabled) {
                val speaker = audioManager.availableCommunicationDevices
                    .firstOrNull {
                        it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                    }
                if (speaker != null) {
                    audioManager.setCommunicationDevice(speaker)
                } else {
                    audioManager.clearCommunicationDevice()
                }
            } else {
                audioManager.clearCommunicationDevice()
            }
        } else {
            try {
                AudioManager::class.java
                    .getMethod(
                        "setSpeakerphoneOn",
                        Boolean::class.javaPrimitiveType
                    )
                    .invoke(audioManager, enabled)
            } catch (_: Throwable) {
            }
        }
    }

    companion object {
        private const val SAMPLE_RATE = 24_000
        private const val FRAME_BYTES = 24_000 / 10 * 2
    }
}

@Serializable
data class ConversationMessage(
    val role: String,
    val text: String
)

@Serializable
data class ConversationRecord(
    val id: String,
    val userId: String,
    val provider: String,
    val createdAt: Long,
    val updatedAt: Long,
    val messages: List<ConversationMessage>,
    private val storedTitle: String? = null
) {
    val title: String
        get() {
            val source = storedTitle?.takeIf { it.isNotBlank() && it != "Conversation" } ?:
                messages.firstOrNull { it.role == "user" }?.text
                    ?: messages.firstOrNull { it.role != "tool" }?.text
                    ?: "Conversation"
            return source.take(60)
        }

    val messageCount: Int
        get() = messages.size

    val contextText: String
        get() {
            val text = messages.filter { it.role != "tool" }.takeLast(20).joinToString("\n") {
                val speaker =
                    when (it.role) {
                        "user" -> "You"
                        "assistant" -> "Agent P"
                        else -> "System"
                    }
                "$speaker: ${it.text}"
            }
            val context =
                "Continue from this earlier conversation. Do not " +
                    "acknowledge or repeat this context unless the " +
                    "user asks; wait for the user's next message.\n\n" +
                    text
            return context.takeLast(12_000)
        }
}

interface ConversationStore {
    fun list(userId: String): List<ConversationRecord>
    fun save(conversation: ConversationRecord)
    fun delete(userId: String, conversationId: String)
    fun deleteAllForUser(userId: String)
    fun exportAll(): List<ConversationRecord>
    fun replaceAll(conversations: List<ConversationRecord>)
}

class ManagedConversationStore(context: Context) : ConversationStore {
    private val file =
        java.io.File(context.filesDir, "conversations.json")
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
    }

    override fun list(userId: String): List<ConversationRecord> =
        synchronized(lock) {
            read()
                .filter { it.userId == userId }
                .sortedByDescending { it.updatedAt }
        }

    override fun save(conversation: ConversationRecord) {
        synchronized(lock) {
            val existing = read().firstOrNull {
                it.userId == conversation.userId &&
                    it.id == conversation.id
            }
            if (existing != null &&
                existing.updatedAt > conversation.updatedAt
            ) {
                return
            }
            val conversations =
                read().filterNot {
                    it.userId == conversation.userId &&
                        it.id == conversation.id
                } + conversation
            write(conversations)
        }
    }

    override fun delete(userId: String, conversationId: String) {
        synchronized(lock) {
            write(
                read().filterNot {
                    it.userId == userId && it.id == conversationId
                }
            )
        }
    }

    override fun deleteAllForUser(userId: String) {
        synchronized(lock) {
            write(
                read().filterNot {
                    it.userId == userId
                }
            )
        }
    }

    private fun read(): List<ConversationRecord> {
        if (!file.exists()) {
            return emptyList()
        }
        return json.decodeFromString(
            file.readText()
        )
    }

    private fun write(conversations: List<ConversationRecord>) {
        val serialized = json.encodeToString(conversations)
        val temporary =
            java.io.File(
                file.parentFile,
                "${file.name}.tmp"
            )
        temporary.writeText(serialized)
        if (!temporary.renameTo(file)) {
            file.writeText(serialized)
            temporary.delete()
        }
    }

    override fun exportAll(): List<ConversationRecord> =
        synchronized(lock) {
            read()
        }

    override fun replaceAll(conversations: List<ConversationRecord>) {
        synchronized(lock) {
            write(conversations)
        }
    }

    companion object {
        private val lock = Any()
    }
}

class DirectoryConversationStore(
    private val root: DocumentFile
) : ConversationStore {
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
    }

    override fun list(userId: String): List<ConversationRecord> =
        synchronized(lock) {
            readAll()
                .filter { it.userId == userId }
                .sortedByDescending { it.updatedAt }
        }

    override fun save(conversation: ConversationRecord) {
        synchronized(lock) {
            val existing = readAll().firstOrNull {
                it.userId == conversation.userId &&
                    it.id == conversation.id
            }

            if (existing != null &&
                existing.updatedAt > conversation.updatedAt
            ) {
                return
            }
            writeConversation(conversationsDirectory(), conversation)
        }
    }

    internal suspend fun writeArtifact(
        conversation: ConversationRecord,
        filename: String,
        content: String,
        operation: ConversationStorageMachine.ArtifactOperation = ConversationStorageMachine.ArtifactOperation.Create
    ): String {
        val writeContext = currentCoroutineContext()
        return synchronized(lock) {
            writeContext.ensureActive()
            require(filename.isNotBlank() && filename != "." && filename != ".." &&
                filename.none { it == '/' || it == '\\' || it == ':' || it.isISOControl() }) {
                "Provide a filename without a path."
            }
            if (!root.canRead() || !root.canWrite()) {
                throw SecurityException("Reconnect the working folder to write the artifact.")
            }
            if (operation == ConversationStorageMachine.ArtifactOperation.Update) {
                val conversationDirectory = root.findFile("AgentPlease")?.findFile("conversations")
                    ?.listFiles()?.firstOrNull { entry ->
                        val metadata = entry.findFile(".agent-please")?.findFile("metadata.json")
                        val stored = metadata?.let(::readText)?.let {
                            json.decodeFromString<StoredConversationMetadata>(it)
                        }
                        stored?.id == conversation.id && stored.userId == conversation.userId
                    }
                val artifactFile = conversationDirectory?.findFile("artifacts")?.findFile(filename)
                check(artifactFile?.isFile == true) { "No artifact named '$filename' exists in this conversation." }
                writeContext.ensureActive()
                writeText(artifactFile, content)
                return@synchronized "artifacts/$filename"
            }
            val conversationDirectory = writeConversation(conversationsDirectory(), conversation,
                preserveExisting = true)
            val artifactDirectory = conversationDirectory.findFile("artifacts")
                ?: conversationDirectory.createDirectory("artifacts")
                ?: error("Could not create the conversation's artifacts folder.")
            check(artifactDirectory.isDirectory) { "The artifacts location is not a folder." }
            check(artifactDirectory.findFile(filename) == null) { "An artifact named '$filename' already exists." }
            val extension = filename.substringAfterLast('.', "").lowercase()
            val mimeType = android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?: "application/octet-stream"
            writeContext.ensureActive()
            val artifactFile = artifactDirectory.createFile(mimeType, filename)
                ?: error("Could not create the artifact.")
            try {
                check(artifactFile.name == filename) { "The working folder could not preserve the artifact filename." }
                writeText(artifactFile, content)
                writeContext.ensureActive()
            } catch (error: Exception) {
                artifactFile.delete()
                throw error
            }
            "artifacts/$filename"
        }
    }

    override fun delete(userId: String, conversationId: String) {
        synchronized(lock) {
            replaceAll(
                readAll().filterNot {
                    it.userId == userId && it.id == conversationId
                }
            )
        }
    }

    override fun deleteAllForUser(userId: String) {
        synchronized(lock) {
            replaceAll(
                readAll().filterNot { it.userId == userId }
            )
        }
    }

    override fun exportAll(): List<ConversationRecord> =
        synchronized(lock) {
            readAll()
        }

    override fun replaceAll(conversations: List<ConversationRecord>) {
        synchronized(lock) {
            val directory = conversationsDirectory()
            for (entry in directory.listFiles()) {
                val metadata = entry.findFile(".agent-please")
                    ?.findFile("metadata.json") ?: continue
                val stored = json.decodeFromString<StoredConversationMetadata>(
                    requireNotNull(readText(metadata))
                )
                if (conversations.none { it.userId == stored.userId && it.id == stored.id }) {
                    check(entry.delete()) { "Could not remove '${stored.title}'." }
                }
            }
            conversations.forEach { writeConversation(directory, it) }
        }
    }

    private fun conversationsDirectory(): DocumentFile {
        val app = root.findFile("AgentPlease")
            ?: root.createDirectory("AgentPlease")
            ?: error("Could not create AgentPlease directory")
        return app.findFile("conversations")
            ?: app.createDirectory("conversations")
            ?: error("Could not create conversations directory")
    }

    private fun readAll(): List<ConversationRecord> {
        val directory = conversationsDirectory()
        return directory.listFiles().mapNotNull { entry ->
            val metadata = entry.findFile(".agent-please")
                ?.findFile("metadata.json")
                ?: return@mapNotNull null
            val metadataText = readText(metadata) ?: return@mapNotNull null
            val stored = runCatching {
                json.decodeFromString<
                    StoredConversationMetadata
                >(metadataText)
            }.getOrNull() ?: return@mapNotNull null
            val metadataDirectory = entry.findFile(".agent-please")
            val messagesFile = metadataDirectory?.findFile("conversation.jsonl")
                ?: metadataDirectory?.listFiles()?.singleOrNull {
                    it.name?.startsWith("conversation.jsonl.") == true
                }
            val messages = messagesFile?.let { requireNotNull(readText(it)) }
                ?.split(Regex("\\r?\\n(?=\\{)"))
                ?.filter { it.isNotBlank() }
                ?.map { json.decodeFromString<StoredConversationMessage>(it) }
                ?.map {
                    ConversationMessage(
                        role = it.role,
                        text = it.text
                    )
                }
                ?.toList()
                ?: emptyList()
            check(messages.size == stored.messageCount) {
                "The transcript for '${stored.title}' is incomplete."
            }
            ConversationRecord(
                id = stored.id,
                userId = stored.userId,
                provider = stored.provider,
                createdAt = stored.createdAt,
                updatedAt = stored.updatedAt,
                messages = messages,
                storedTitle = stored.title
            )
        }
    }

    private fun writeConversation(
        directory: DocumentFile,
        conversation: ConversationRecord,
        preserveExisting: Boolean = false
    ): DocumentFile {
        val timestamp = java.text.SimpleDateFormat(
            "yyyyMMddHHmmss",
            java.util.Locale.US
        ).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
        }.format(java.util.Date(conversation.createdAt))
        val slug = conversation.title
            .lowercase()
            .replace(Regex("[^a-z0-9]+") , "-")
            .trim('-')
            .take(60)
            .ifEmpty { "conversation" }
        val baseName = "$timestamp-$slug"
        var name = baseName
        var suffix = 2
        var target = directory.listFiles().firstOrNull { entry ->
            val metadata = entry.findFile(".agent-please")?.findFile("metadata.json")
            val stored = metadata?.let(::readText)?.let {
                json.decodeFromString<StoredConversationMetadata>(it)
            }
            stored?.id == conversation.id && stored.userId == conversation.userId
        } ?: directory.findFile(name)
        while (target != null) {
            val metadata = target.findFile(".agent-please")
                ?.findFile("metadata.json")
            val stored = metadata?.let(::readText)?.let {
                runCatching {
                    json.decodeFromString<StoredConversationMetadata>(it)
                }.getOrNull()
            }
            if (stored?.id == conversation.id &&
                stored.userId == conversation.userId
            ) {
                if (preserveExisting) return target
                break
            }
            name = "$baseName-$suffix"
            suffix += 1
            target = directory.findFile(name)
        }
        val targetDirectory = target ?: directory.createDirectory(name)
            ?: error("Could not create conversation directory")
        val metadataDirectory = targetDirectory.findFile(".agent-please")
            ?: targetDirectory.createDirectory(".agent-please")
            ?: error("Could not create metadata directory")
        val metadata = StoredConversationMetadata(
            schemaVersion = 1,
            id = conversation.id,
            userId = conversation.userId,
            title = conversation.title,
            provider = conversation.provider,
            createdAt = conversation.createdAt,
            updatedAt = conversation.updatedAt,
            messageCount = conversation.messages.size
        )
        metadataDirectory.findFile("metadata.json")
            ?.delete()
        val metadataFile = metadataDirectory.createFile(
            "application/json",
            "metadata.json"
        ) ?: error("Could not create conversation metadata.")
        writeText(metadataFile, json.encodeToString(metadata))
        val log = conversation.messages.joinToString("\n") {
            Json.encodeToString(
                StoredConversationMessage(
                    role = it.role,
                    text = it.text
                )
            )
        }
        metadataDirectory.findFile("conversation.jsonl")
            ?.delete()
        val messagesFile = metadataDirectory.createFile(
            "application/octet-stream",
            "conversation.jsonl"
        ) ?: error("Could not create the conversation transcript.")
        writeText(messagesFile, if (log.isEmpty()) "" else "$log\n")
        return targetDirectory
    }

    private fun readText(file: DocumentFile): String? =
        file.uri.let { uri ->
            currentContentResolver?.openInputStream(uri)
                ?.bufferedReader()
                ?.use { it.readText() }
        }

    private fun writeText(file: DocumentFile, value: String) {
        val stream = currentContentResolver?.openOutputStream(file.uri, "wt")
            ?: error("Could not open '${file.name}' for writing.")
        stream.bufferedWriter().use { it.write(value) }
    }

    companion object {
        private val lock = Any()
        private var currentContentResolver: ContentResolver? = null

        fun withContentResolver(resolver: ContentResolver) {
            currentContentResolver = resolver
        }
    }
}

@Serializable
private data class StoredConversationMetadata(
    val schemaVersion: Int,
    val id: String,
    val userId: String,
    val title: String,
    val provider: String,
    val createdAt: Long,
    val updatedAt: Long,
    val messageCount: Int
)

@Serializable
private data class StoredConversationMessage(
    val role: String,
    val text: String
)

class ConversationHistoryMachine(
    private val userId: String,
    initialState: State = State.Loading,
    private val actors: Actors,
    private val scope: CoroutineScope
) {
    sealed interface State {
        data object Loading : State
        data class Ready(
            val conversations: List<ConversationRecord>
        ) : State
        data class Failed(val message: String) : State
    }

    sealed interface Event {
        data object Appeared : Event
        data class ConversationsLoaded(
            val conversations: List<ConversationRecord>
        ) : Event
        data class LoadFailed(val message: String) : Event
        data class DeleteRequested(
            val conversationId: String
        ) : Event
        data class DeleteSucceeded(
            val conversationId: String
        ) : Event
        data class DeleteFailed(val message: String) : Event
    }

    sealed interface Effect {
        data object Load : Effect
        data class Delete(
            val conversationId: String
        ) : Effect
    }

    data class Transition(
        val state: State,
        val effect: Effect? = null
    )

    data class Actors(
        val list: suspend () -> List<ConversationRecord>,
        val delete: suspend (String) -> Unit
    )

    private val _state =
        MutableStateFlow(initialState)
    val state: StateFlow<State> =
        _state.asStateFlow()

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.state
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        scope.launch {
            when (effect) {
                Effect.Load -> {
                    try {
                        send(
                            Event.ConversationsLoaded(
                                actors.list()
                            )
                        )
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.LoadFailed(
                                error.message
                                    ?: error.toString()
                            )
                        )
                    }
                }
                is Effect.Delete -> {
                    try {
                        actors.delete(effect.conversationId)
                        send(
                            Event.DeleteSucceeded(
                                effect.conversationId
                            )
                        )
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.DeleteFailed(
                                error.message
                                    ?: error.toString()
                            )
                        )
                    }
                }
            }
        }
    }

    companion object {
        fun transition(
            from: State,
            on: Event
        ): Transition =
            when (from) {
                State.Loading ->
                    when (on) {
                        Event.Appeared ->
                            Transition(State.Loading, Effect.Load)
                        is Event.ConversationsLoaded ->
                            Transition(State.Ready(on.conversations))
                        is Event.LoadFailed ->
                            Transition(State.Failed(on.message))
                        else -> Transition(from)
                    }
                is State.Ready ->
                    when (on) {
                        Event.Appeared ->
                            Transition(State.Loading, Effect.Load)
                        is Event.ConversationsLoaded ->
                            Transition(State.Ready(on.conversations))
                        is Event.LoadFailed ->
                            Transition(State.Failed(on.message))
                        is Event.DeleteRequested ->
                            Transition(from, Effect.Delete(on.conversationId))
                        is Event.DeleteSucceeded ->
                            Transition(
                                State.Ready(
                                    from.conversations.filterNot {
                                        it.id == on.conversationId
                                    }
                                )
                            )
                        is Event.DeleteFailed ->
                            Transition(State.Failed(on.message))
                    }
                is State.Failed ->
                    when (on) {
                        Event.Appeared ->
                            Transition(State.Loading, Effect.Load)
                        else -> Transition(from)
                    }
            }
    }
}

fun liveConversationHistoryActors(
    userId: String,
    store: ConversationStore?
): ConversationHistoryMachine.Actors {
    return ConversationHistoryMachine.Actors(
        list = {
            withContext(Dispatchers.IO) {
                checkNotNull(store) { "Conversation storage is unavailable." }.list(userId)
            }
        },
        delete = { conversationId ->
            withContext(Dispatchers.IO) {
                checkNotNull(store) { "Conversation storage is unavailable." }.delete(userId, conversationId)
            }
        }
    )
}

class LiveConversationCoordinator(
    private val scope: CoroutineScope,
    private val makeMachine: (String, ConversationRecord?) -> LiveConversationMachine
) {
    sealed interface State {
        data object Idle : State
        data class Ongoing(
            val machine: LiveConversationMachine,
            val conversationID: String?
        ) : State
        data class Ended(
            val machine: LiveConversationMachine
        ) : State
    }

    sealed interface Event {
        data class Open(
            val userId: String,
            val startImmediately: Boolean = false
        ) : Event
        data class Continue(
            val userId: String,
            val conversation: ConversationRecord
        ) : Event
        data class MachineStateChanged(
            val machine: LiveConversationMachine,
            val childState: LiveConversationMachine.State
        ) : Event
        data object Dismissed : Event
        data object SessionEnded : Event
    }

    sealed interface Destination {
        data class Conversation(val userId: String) : Destination
        data class Continuation(
            val userId: String,
            val context: String
        ) : Destination
    }

    data class Presentation(
        val machine: LiveConversationMachine,
        val destination: Destination
    )

    sealed interface Effect {
        data class Start(
            val machine: LiveConversationMachine
        ) : Effect
        data class End(
            val machine: LiveConversationMachine
        ) : Effect
        data class Observe(
            val machine: LiveConversationMachine
        ) : Effect
        data class Dispose(
            val machine: LiveConversationMachine
        ) : Effect
    }

    data class Transition(
        val state: State,
        val effects: List<Effect> = emptyList(),
        val presentation: Presentation? = null
    )

    private val _state = MutableStateFlow<State>(State.Idle)
    val state: StateFlow<State> = _state.asStateFlow()

    private var observationJob: Job? = null

    val activeMachine: LiveConversationMachine?
        get() =
            when (val current = _state.value) {
                State.Idle -> null
                is State.Ongoing -> current.machine
                is State.Ended -> current.machine
            }

    val ongoingConversationID: String?
        get() =
            when (val current = _state.value) {
                is State.Ongoing -> current.conversationID
                State.Idle,
                is State.Ended -> null
            }

    fun send(event: Event): Presentation? {
        val transition = transition(_state.value, event)
        _state.value = transition.state
        transition.effects.forEach { effect ->
            when (effect) {
                is Effect.Start ->
                    effect.machine.send(
                        LiveConversationMachine.Event.StartRequested
                    )
                is Effect.End ->
                    effect.machine.send(
                        LiveConversationMachine.Event.EndRequested
                    )
                is Effect.Observe -> observe(effect.machine)
                is Effect.Dispose -> {
                    observationJob?.cancel()
                    effect.machine.dispose()
                }
            }
        }
        return transition.presentation
    }

    private fun transition(from: State, on: Event): Transition =
        when (from) {
            State.Idle ->
                when (on) {
                    is Event.Open -> {
                        val machine = makeMachine(on.userId, null)
                        Transition(
                            state = State.Ongoing(
                                machine,
                                machine.state.value.conversationID()
                            ),
                            effects = buildList {
                                add(Effect.Observe(machine))
                                if (on.startImmediately) add(Effect.Start(machine))
                            },
                            presentation = Presentation(
                                machine,
                                Destination.Conversation(on.userId)
                            )
                        )
                    }
                    is Event.Continue -> {
                        val machine =
                            makeMachine(on.userId, on.conversation)
                        Transition(
                            state = State.Ongoing(
                                machine,
                                machine.state.value.conversationID()
                            ),
                            effects = listOf(Effect.Observe(machine), Effect.Start(machine)),
                            presentation = Presentation(
                                machine,
                                Destination.Continuation(
                                    on.userId,
                                    on.conversation.contextText
                                )
                            )
                        )
                    }
                    else -> Transition(from)
                }

            is State.Ongoing ->
                when (on) {
                    is Event.Open ->
                        Transition(
                            state = from,
                            effects = if (
                                on.startImmediately &&
                                from.machine.state.value == LiveConversationMachine.State.Idle
                            ) {
                                listOf(Effect.Start(from.machine))
                            } else {
                                emptyList()
                            },
                            presentation = Presentation(
                                from.machine,
                                Destination.Conversation(on.userId)
                            )
                        )
                    is Event.Continue ->
                        if (from.conversationID == on.conversation.id) {
                            Transition(
                                state = from,
                                presentation = Presentation(
                                    from.machine,
                                    Destination.Conversation(on.userId)
                                )
                            )
                        } else {
                            val machine =
                                makeMachine(on.userId, on.conversation)
                            Transition(
                                state = State.Ongoing(
                                    machine,
                                    machine.state.value.conversationID()
                                ),
                                effects = listOf(
                                    Effect.End(from.machine),
                                    Effect.Dispose(from.machine),
                                    Effect.Observe(machine),
                                    Effect.Start(machine)
                                ),
                                presentation = Presentation(
                                    machine,
                                    Destination.Continuation(
                                        on.userId,
                                        on.conversation.contextText
                                    )
                                )
                            )
                        }
                    is Event.MachineStateChanged ->
                        if (on.machine === from.machine) {
                            Transition(
                                coordinatorState(
                                    on.childState,
                                    from.machine
                                )
                            )
                        } else {
                            Transition(from)
                        }
                    Event.Dismissed -> Transition(from)
                    Event.SessionEnded ->
                        Transition(
                            State.Idle,
                            effects = listOf(
                                Effect.End(from.machine),
                                Effect.Dispose(from.machine)
                            )
                        )
                }

            is State.Ended ->
                when (on) {
                    is Event.Open -> {
                        val machine = makeMachine(on.userId, null)
                        Transition(
                            state = State.Ongoing(
                                machine,
                                machine.state.value.conversationID()
                            ),
                            effects = buildList {
                                add(Effect.Observe(machine))
                                if (on.startImmediately) add(Effect.Start(machine))
                            },
                            presentation = Presentation(
                                machine,
                                Destination.Conversation(on.userId)
                            )
                        )
                    }
                    is Event.Continue -> {
                        val machine =
                            makeMachine(on.userId, on.conversation)
                        Transition(
                            state = State.Ongoing(
                                machine,
                                machine.state.value.conversationID()
                            ),
                            effects = listOf(Effect.Observe(machine), Effect.Start(machine)),
                            presentation = Presentation(
                                machine,
                                Destination.Continuation(
                                    on.userId,
                                    on.conversation.contextText
                                )
                            )
                        )
                    }
                    is Event.MachineStateChanged ->
                        if (on.machine === from.machine) {
                            Transition(
                                coordinatorState(
                                    on.childState,
                                    from.machine
                                )
                            )
                        } else {
                            Transition(from)
                        }
                    Event.Dismissed ->
                        Transition(
                            State.Idle,
                            effects = listOf(
                                Effect.Dispose(from.machine)
                            )
                        )
                    Event.SessionEnded ->
                        Transition(
                            State.Idle,
                            effects = listOf(
                                Effect.Dispose(from.machine)
                            )
                        )
                }
        }

    private fun coordinatorState(
        childState: LiveConversationMachine.State,
        machine: LiveConversationMachine
    ): State =
        when (childState) {
            LiveConversationMachine.State.Idle,
            LiveConversationMachine.State.SignedOut -> State.Idle
            LiveConversationMachine.State.RequestingPermission,
            is LiveConversationMachine.State.CreatingSession,
            is LiveConversationMachine.State.Active ->
                State.Ongoing(
                    machine,
                    childState.conversationID()
                )
            is LiveConversationMachine.State.Failed,
            is LiveConversationMachine.State.Ended ->
                State.Ended(machine)
        }

    private fun LiveConversationMachine.State.conversationID(): String? =
        when (this) {
            is LiveConversationMachine.State.CreatingSession ->
                conversationId
            is LiveConversationMachine.State.Active ->
                conversation.conversationId
            else -> null
        }

    private fun observe(machine: LiveConversationMachine) {
        observationJob?.cancel()
        val initialState = machine.state.value
        observationJob = scope.launch {
            machine.state.dropWhile { it === initialState }.collect { childState ->
                send(
                    Event.MachineStateChanged(
                        machine,
                        childState
                    )
                )
            }
        }
    }
}