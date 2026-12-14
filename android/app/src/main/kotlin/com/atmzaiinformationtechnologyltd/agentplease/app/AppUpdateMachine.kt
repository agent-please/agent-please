package com.atmzaiinformationtechnologyltd.agentplease.app

import android.app.Activity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.IntentSenderRequest
import com.atmzaiinformationtechnologyltd.agentplease.BuildConfig
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine

class AppUpdateMachine(
    private val actors: Actors,
    private val scope: CoroutineScope,
    initialState: State = State.Idle
) {
    enum class StoreInstallStatus {
        UNKNOWN,
        PENDING,
        DOWNLOADING,
        DOWNLOADED,
        INSTALLING,
        INSTALLED,
        FAILED,
        CANCELED
    }

    data class StoreUpdate(
        val isUpdateAvailable: Boolean,
        val availableVersionCode: Int,
        val isFlexibleUpdateAllowed: Boolean,
        val installStatus: StoreInstallStatus
    )

    sealed interface State {
        data object Idle : State
        data object Checking : State
        data object UpToDate : State
        data class Available(val availableVersionCode: Int) : State
        data class Starting(val availableVersionCode: Int) : State
        data class Downloading(val availableVersionCode: Int) : State
        data object Downloaded : State
        data object Completing : State
        data object Dismissed : State
        data class Failed(val message: String) : State
    }

    sealed interface Event {
        data object Appeared : Event
        data class CheckSucceeded(val update: StoreUpdate) : Event
        data class CheckFailed(val message: String) : Event
        data object UpdateRequested : Event
        data class StartUpdateCompleted(val started: Boolean) : Event
        data class UpdateFlowFinished(val accepted: Boolean) : Event
        data class InstallStatusChanged(
            val status: StoreInstallStatus
        ) : Event
        data object RestartRequested : Event
        data object CompletionFinished : Event
        data class CompletionFailed(val message: String) : Event
        data object Dismissed : Event
    }

    sealed interface Effect {
        data object CheckForUpdate : Effect
        data object StartFlexibleUpdate : Effect
        data object ObserveInstallStatus : Effect
        data object CompleteUpdate : Effect
    }

    data class Transition(
        val state: State,
        val effect: Effect? = null
    )

    data class Actors(
        val checkForUpdate: suspend () -> StoreUpdate,
        val startFlexibleUpdate: suspend () -> Boolean,
        val observeInstallStatus: () -> Flow<StoreInstallStatus>,
        val completeUpdate: () -> Unit
    )

    private val _state = MutableStateFlow(initialState)
    val state: StateFlow<State> = _state.asStateFlow()

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.state
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        scope.launch {
            when (effect) {
                Effect.CheckForUpdate ->
                    try {
                        send(Event.CheckSucceeded(actors.checkForUpdate()))
                    } catch (error: kotlinx.coroutines.CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.CheckFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
                Effect.StartFlexibleUpdate ->
                    try {
                        send(
                            Event.StartUpdateCompleted(
                                actors.startFlexibleUpdate()
                            )
                        )
                    } catch (error: kotlinx.coroutines.CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(Event.StartUpdateCompleted(false))
                    }
                Effect.ObserveInstallStatus ->
                    try {
                        actors.observeInstallStatus().collect {
                            send(Event.InstallStatusChanged(it))
                        }
                    } catch (error: kotlinx.coroutines.CancellationException) {
                        throw error
                    } catch (_: Throwable) {
                        send(Event.StartUpdateCompleted(false))
                    }
                Effect.CompleteUpdate ->
                    try {
                        actors.completeUpdate()
                        send(Event.CompletionFinished)
                    } catch (error: kotlinx.coroutines.CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.CompletionFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
            }
        }
    }

    companion object {
        fun transition(from: State, on: Event): Transition =
            when (from) {
                State.Idle -> when (on) {
                    Event.Appeared ->
                        Transition(State.Checking, Effect.CheckForUpdate)
                    else -> Transition(from)
                }
                State.Checking -> when (on) {
                    is Event.CheckSucceeded ->
                        when {
                            on.update.installStatus ==
                                StoreInstallStatus.DOWNLOADED ->
                                Transition(State.Downloaded)
                            on.update.installStatus ==
                                StoreInstallStatus.PENDING ||
                                on.update.installStatus ==
                                StoreInstallStatus.DOWNLOADING ||
                                on.update.installStatus ==
                                StoreInstallStatus.INSTALLING ->
                                Transition(
                                    State.Downloading(
                                        on.update.availableVersionCode
                                    ),
                                    Effect.ObserveInstallStatus
                                )
                            on.update.isUpdateAvailable &&
                                on.update.isFlexibleUpdateAllowed &&
                                on.update.availableVersionCode > 0 ->
                                Transition(
                                    State.Available(
                                        on.update.availableVersionCode
                                    )
                                )
                            else -> Transition(State.UpToDate)
                        }
                    is Event.CheckFailed -> Transition(State.Failed(on.message))
                    else -> Transition(from)
                }
                is State.Available -> when (on) {
                    Event.UpdateRequested ->
                        Transition(
                            State.Starting(from.availableVersionCode),
                            Effect.StartFlexibleUpdate
                        )
                    Event.Dismissed -> Transition(State.Dismissed)
                    else -> Transition(from)
                }
                is State.Starting -> when (on) {
                    is Event.StartUpdateCompleted ->
                        if (on.started) {
                            Transition(from)
                        } else {
                            Transition(
                                State.Available(from.availableVersionCode)
                            )
                        }
                    is Event.UpdateFlowFinished ->
                        if (on.accepted) {
                            Transition(
                                State.Downloading(from.availableVersionCode),
                                Effect.ObserveInstallStatus
                            )
                        } else {
                            Transition(State.Dismissed)
                        }
                    Event.Dismissed -> Transition(State.Dismissed)
                    else -> Transition(from)
                }
                is State.Downloading -> when (on) {
                    is Event.InstallStatusChanged ->
                        when (on.status) {
                            StoreInstallStatus.DOWNLOADED ->
                                Transition(State.Downloaded)
                            StoreInstallStatus.INSTALLED ->
                                Transition(State.UpToDate)
                            StoreInstallStatus.FAILED,
                            StoreInstallStatus.CANCELED ->
                                Transition(
                                    State.Available(from.availableVersionCode)
                                )
                            else -> Transition(from)
                        }
                    else -> Transition(from)
                }
                State.Downloaded -> when (on) {
                    Event.RestartRequested ->
                        Transition(State.Completing, Effect.CompleteUpdate)
                    Event.Dismissed -> Transition(State.Dismissed)
                    else -> Transition(from)
                }
                State.Completing -> when (on) {
                    Event.CompletionFinished -> Transition(State.UpToDate)
                    is Event.CompletionFailed ->
                        Transition(State.Failed(on.message))
                    else -> Transition(from)
                }
                is State.Failed -> when (on) {
                    Event.Dismissed -> Transition(State.Dismissed)
                    else -> Transition(from)
                }
                State.UpToDate,
                State.Dismissed -> Transition(from)
            }
    }
}

fun liveAppUpdateActors(
    activity: Activity,
    updateLauncher: ActivityResultLauncher<IntentSenderRequest>
): AppUpdateMachine.Actors {
    val appUpdateManager = AppUpdateManagerFactory.create(activity)
    return AppUpdateMachine.Actors(
        checkForUpdate = check@ {
            if (BuildConfig.FORCED_UPDATE_VERSION > 0) {
                return@check AppUpdateMachine.StoreUpdate(
                    isUpdateAvailable = true,
                    availableVersionCode = BuildConfig.FORCED_UPDATE_VERSION,
                    isFlexibleUpdateAllowed = true,
                    installStatus = AppUpdateMachine.StoreInstallStatus.UNKNOWN
                )
            }
            val appUpdateInfo = suspendCancellableCoroutine { continuation ->
                appUpdateManager.appUpdateInfo
                    .addOnSuccessListener { continuation.resume(it) }
                    .addOnFailureListener {
                        continuation.resumeWithException(it)
                    }
            }
            val availability = appUpdateInfo.updateAvailability()
            val isUpdateAvailable =
                availability == UpdateAvailability.UPDATE_AVAILABLE ||
                    availability ==
                    UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS
            val installStatus = when (appUpdateInfo.installStatus()) {
                InstallStatus.PENDING ->
                    AppUpdateMachine.StoreInstallStatus.PENDING
                InstallStatus.DOWNLOADING ->
                    AppUpdateMachine.StoreInstallStatus.DOWNLOADING
                InstallStatus.DOWNLOADED ->
                    AppUpdateMachine.StoreInstallStatus.DOWNLOADED
                InstallStatus.INSTALLING ->
                    AppUpdateMachine.StoreInstallStatus.INSTALLING
                InstallStatus.INSTALLED ->
                    AppUpdateMachine.StoreInstallStatus.INSTALLED
                InstallStatus.FAILED ->
                    AppUpdateMachine.StoreInstallStatus.FAILED
                InstallStatus.CANCELED ->
                    AppUpdateMachine.StoreInstallStatus.CANCELED
                else -> AppUpdateMachine.StoreInstallStatus.UNKNOWN
            }
            AppUpdateMachine.StoreUpdate(
                isUpdateAvailable = isUpdateAvailable,
                availableVersionCode =
                    if (isUpdateAvailable) {
                        appUpdateInfo.availableVersionCode()
                    } else {
                        0
                    },
                isFlexibleUpdateAllowed =
                    appUpdateInfo.isUpdateTypeAllowed(
                        AppUpdateType.FLEXIBLE
                    ),
                installStatus = installStatus
            )
        },
        startFlexibleUpdate = {
            val appUpdateInfo = suspendCancellableCoroutine { continuation ->
                appUpdateManager.appUpdateInfo
                    .addOnSuccessListener { continuation.resume(it) }
                    .addOnFailureListener {
                        continuation.resumeWithException(it)
                    }
            }
            val availability = appUpdateInfo.updateAvailability()
            val canStart =
                (availability == UpdateAvailability.UPDATE_AVAILABLE ||
                    availability ==
                    UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS) &&
                    appUpdateInfo.isUpdateTypeAllowed(
                        AppUpdateType.FLEXIBLE
                    )
            if (canStart) {
                appUpdateManager.startUpdateFlowForResult(
                    appUpdateInfo,
                    updateLauncher,
                    AppUpdateOptions
                        .newBuilder(AppUpdateType.FLEXIBLE)
                        .build()
                )
            }
            canStart
        },
        observeInstallStatus = {
            callbackFlow {
                val listener = InstallStateUpdatedListener { state ->
                    val status = when (state.installStatus()) {
                        InstallStatus.PENDING ->
                            AppUpdateMachine.StoreInstallStatus.PENDING
                        InstallStatus.DOWNLOADING ->
                            AppUpdateMachine.StoreInstallStatus.DOWNLOADING
                        InstallStatus.DOWNLOADED ->
                            AppUpdateMachine.StoreInstallStatus.DOWNLOADED
                        InstallStatus.INSTALLING ->
                            AppUpdateMachine.StoreInstallStatus.INSTALLING
                        InstallStatus.INSTALLED ->
                            AppUpdateMachine.StoreInstallStatus.INSTALLED
                        InstallStatus.FAILED ->
                            AppUpdateMachine.StoreInstallStatus.FAILED
                        InstallStatus.CANCELED ->
                            AppUpdateMachine.StoreInstallStatus.CANCELED
                        else -> AppUpdateMachine.StoreInstallStatus.UNKNOWN
                    }
                    trySend(status)
                }
                appUpdateManager.registerListener(listener)
                awaitClose {
                    appUpdateManager.unregisterListener(listener)
                }
            }
        },
        completeUpdate = {
            appUpdateManager.completeUpdate()
        }
    )
}