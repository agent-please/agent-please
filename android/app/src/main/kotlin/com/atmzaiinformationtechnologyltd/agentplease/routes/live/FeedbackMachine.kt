package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransportActors
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransitionTransportMachine
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.UserTransition
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.UserTransitionResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

enum class FeedbackKind(
    val wireValue: String,
    val label: String
) {
    Bug("bug", "Bug report"),
    Feature("feature", "Feature request"),
    Feedback("feedback", "General feedback");

    companion object {
        fun fromWireValue(value: String?): FeedbackKind =
            entries.firstOrNull { it.wireValue == value } ?: Feedback
    }
}

class FeedbackMachine(
    private val userId: String,
    private val scope: CoroutineScope,
    private val transportActors: TransportActors,
    private val appVersion: String?,
    private val onResolved: (ToolCall, Resolution) -> Unit = { _, _ -> }
) {
    data class ToolCall(
        val name: String,
        val callId: String,
        val contentId: String? = null,
        val kind: FeedbackKind = FeedbackKind.Feedback,
        val title: String = "",
        val description: String = ""
    )

    data class ToolResponse(
        val name: String,
        val callId: String,
        val contentId: String? = null,
        val responseJson: String
    )

    sealed interface Resolution {
        data class Submitted(
            val issueUrl: String,
            val issueNumber: Int,
            val kind: FeedbackKind,
            val supportId: String
        ) : Resolution
        data object Cancelled : Resolution
        data class Failed(val message: String) : Resolution
    }

    sealed interface State {
        data object Closed : State
        data object Editing : State
        data object Submitting : State
        data class Submitted(
            val issueUrl: String,
            val issueNumber: Int,
            val kind: FeedbackKind,
            val supportId: String
        ) : State
        data class Failed(val message: String) : State
    }

    sealed interface Event {
        data class Opened(
            val kind: FeedbackKind = FeedbackKind.Feedback,
            val title: String = "",
            val description: String = "",
            val toolCall: ToolCall? = null
        ) : Event
        data class KindChanged(val value: FeedbackKind) : Event
        data class TitleChanged(val value: String) : Event
        data class DescriptionChanged(val value: String) : Event
        data object SubmitRequested : Event
        data object CancelRequested : Event
        data object Dismissed : Event
        data class SubmitSucceeded(
            val issueUrl: String,
            val issueNumber: Int,
            val kind: FeedbackKind,
            val supportId: String
        ) : Event
        data class SubmitFailed(val message: String) : Event
    }

    sealed interface Effect {
        data object Submit : Effect
        data class Resolve(
            val toolCall: ToolCall,
            val resolution: Resolution
        ) : Effect
    }

    data class Snapshot(
        val state: State = State.Closed,
        val kind: FeedbackKind = FeedbackKind.Feedback,
        val title: String = "",
        val description: String = "",
        val toolCall: ToolCall? = null
    )

    data class Transition(
        val snapshot: Snapshot,
        val effect: Effect? = null
    )

    var state by mutableStateOf<State>(State.Closed)
        private set
    var kind by mutableStateOf(FeedbackKind.Feedback)
        private set
    var title by mutableStateOf("")
        private set
    var description by mutableStateOf("")
        private set

    private var toolCall: ToolCall? = null

    fun send(event: Event) {
        val transition = transition(
            Snapshot(
                state = state,
                kind = kind,
                title = title,
                description = description,
                toolCall = toolCall
            ),
            event
        )
        state = transition.snapshot.state
        kind = transition.snapshot.kind
        title = transition.snapshot.title
        description = transition.snapshot.description
        toolCall = transition.snapshot.toolCall
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        when (effect) {
            Effect.Submit -> {
                val submittedKind = kind
                val submittedTitle = title
                val submittedDescription = description
                scope.launch {
                    val result = try {
                        TransitionTransportMachine.perform(
                            TransitionTransportMachine.Request.User(
                                transition = UserTransition.FeedbackSubmitted(
                                    kind = submittedKind,
                                    title = submittedTitle,
                                    description = submittedDescription,
                                    platform = "android",
                                    appVersion = appVersion
                                ),
                                userId = userId
                            ),
                            actors = transportActors
                        )
                    } catch (error: Throwable) {
                        send(
                            Event.SubmitFailed(
                                error.message
                                    ?: "The feedback could not be submitted."
                            )
                        )
                        return@launch
                    }
                    when (result) {
                        is UserTransitionResult.FeedbackSubmitted ->
                            send(
                                Event.SubmitSucceeded(
                                    issueUrl = result.issueUrl,
                                    issueNumber = result.issueNumber,
                                    kind = result.kind,
                                    supportId = result.supportId
                                )
                            )
                        else ->
                            send(
                                Event.SubmitFailed(
                                    "The feedback response was invalid."
                                )
                            )
                    }
                }
            }
            is Effect.Resolve ->
                onResolved(effect.toolCall, effect.resolution)
        }
    }

    companion object {
        const val TOOL_NAME = "submit_feedback"

        fun transition(
            snapshot: Snapshot,
            event: Event
        ): Transition {
            var next = snapshot
            when (event) {
                is Event.Opened -> {
                    next = next.copy(
                        state = State.Editing,
                        kind = event.kind,
                        title = event.title,
                        description = event.description,
                        toolCall = event.toolCall
                    )
                }
                is Event.KindChanged -> {
                    if (snapshot.state == State.Editing ||
                        snapshot.state == State.Submitting
                    ) {
                        next = next.copy(kind = event.value)
                    }
                }
                is Event.TitleChanged -> {
                    if (snapshot.state == State.Editing ||
                        snapshot.state == State.Submitting
                    ) {
                        next = next.copy(title = event.value)
                    }
                }
                is Event.DescriptionChanged -> {
                    if (snapshot.state == State.Editing ||
                        snapshot.state == State.Submitting
                    ) {
                        next = next.copy(description = event.value)
                    }
                }
                Event.SubmitRequested -> {
                    if (snapshot.state == State.Editing ||
                        snapshot.state is State.Failed
                    ) {
                        val trimmedTitle =
                            snapshot.title.trim()
                        val trimmedDescription =
                            snapshot.description.trim()
                        if (trimmedTitle.isEmpty() ||
                            trimmedTitle.length > 200
                        ) {
                            next = next.copy(
                                state = State.Failed(
                                    if (trimmedTitle.isEmpty()) {
                                        "Add a short title for your feedback."
                                    } else {
                                        "The title must be 200 characters or fewer."
                                    }
                                )
                            )
                        } else if (trimmedDescription.isEmpty() ||
                            trimmedDescription.length > 20_000
                        ) {
                            next = next.copy(
                                state = State.Failed(
                                    if (trimmedDescription.isEmpty()) {
                                        "Describe your feedback."
                                    } else {
                                        "The description must be 20,000 characters or fewer."
                                    }
                                )
                            )
                        } else {
                            next = next.copy(
                                state = State.Submitting,
                                title = trimmedTitle,
                                description = trimmedDescription
                            )
                            return Transition(
                                next,
                                Effect.Submit
                            )
                        }
                    }
                }
                is Event.SubmitSucceeded -> {
                    next = next.copy(
                        state = State.Submitted(
                            issueUrl = event.issueUrl,
                            issueNumber = event.issueNumber,
                            kind = event.kind,
                            supportId = event.supportId
                        )
                    )
                    snapshot.toolCall?.let {
                        return Transition(
                            next,
                            Effect.Resolve(
                                it,
                                Resolution.Submitted(
                                    issueUrl = event.issueUrl,
                                    issueNumber = event.issueNumber,
                                    kind = event.kind,
                                    supportId = event.supportId
                                )
                            )
                        )
                    }
                }
                is Event.SubmitFailed -> {
                    next = next.copy(
                                        state = State.Failed(event.message),
                                        toolCall = null
                                    )
                    snapshot.toolCall?.let {
                        return Transition(
                            next,
                            Effect.Resolve(
                                it,
                                Resolution.Failed(event.message)
                            )
                        )
                    }
                }
                Event.CancelRequested -> {
                    next = next.copy(
                        state = State.Closed,
                        toolCall = null
                    )
                    snapshot.toolCall?.let {
                        return Transition(
                            next,
                            Effect.Resolve(
                                it,
                                Resolution.Cancelled
                            )
                        )
                    }
                }
                Event.Dismissed ->
                    next = next.copy(state = State.Closed)
            }
            return Transition(next)
        }
    }
}