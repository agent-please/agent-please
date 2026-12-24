package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

class ConversationHandoffMachine(
    private val scope: CoroutineScope,
    private val storageProvider: () -> ConversationStore?
) {
    @Serializable
    data class Package(
        val manifest: Manifest
    )

    @Serializable
    data class Manifest(
        val schemaVersion: Int,
        val exportedAt: Long,
        val source: String,
        val conversations: List<ConversationRecord>,
        val grants: List<GrantReference> = emptyList()
    )

    @Serializable
    data class GrantReference(
        val shareId: String,
        val displayName: String,
        val requiredForResume: Boolean
    )

    sealed interface State {
        data object Idle : State
        data object Exporting : State
        data object Exported : State
        data object Importing : State
        data object Imported : State
    }

    sealed interface Event {
        data object ExportRequested : Event
        data class ImportRequested(val json: String) : Event
        data object Dismissed : Event
        data class ExportCompleted(val packageData: Package) : Event
        data class ExportFailed(val message: String) : Event
        data class ImportCompleted(val count: Int) : Event
        data class ImportFailed(val message: String) : Event
    }

    sealed interface Effect {
        data object Export : Effect
        data class Import(val json: String) : Effect
    }

    data class Snapshot(
        val state: State = State.Idle,
        val exported: Package? = null,
        val importedConversationCount: Int = 0,
        val errorMessage: String? = null
    )

    data class Transition(
        val snapshot: Snapshot,
        val effect: Effect? = null
    )

    private val _state = MutableStateFlow(Snapshot())
    val state: StateFlow<Snapshot> = _state.asStateFlow()
    private val json = Json { ignoreUnknownKeys = true }

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.snapshot
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        scope.launch {
            when (effect) {
                Effect.Export -> {
                    val store = storageProvider()
                    if (store == null) {
                        send(
                            Event.ExportFailed(
                                "Reconnect the working folder to export."
                            )
                        )
                    } else {
                        try {
                            val manifest = Manifest(
                                schemaVersion = 1,
                                exportedAt = System.currentTimeMillis(),
                                source = "android",
                                conversations = store.exportAll()
                            )
                            val packageData = Package(manifest)
                            _state.value = _state.value.copy(
                                exported = packageData,
                                errorMessage = null
                            )
                            send(Event.ExportCompleted(packageData))
                        } catch (error: Throwable) {
                            send(
                                Event.ExportFailed(
                                    error.message ?: error.toString()
                                )
                            )
                        }
                    }
                }
                is Effect.Import -> {
                    val store = storageProvider()
                    if (store == null) {
                        send(
                            Event.ImportFailed(
                                "Reconnect the working folder to import."
                            )
                        )
                    } else {
                        try {
                            val packageData = json.decodeFromString<Package>(
                                effect.json
                            )
                            require(packageData.manifest.schemaVersion == 1)
                            packageData.manifest.conversations.forEach {
                                store.save(it)
                            }
                            _state.value = _state.value.copy(
                                importedConversationCount =
                                    packageData.manifest.conversations.size,
                                errorMessage = null
                            )
                            send(
                                Event.ImportCompleted(
                                    packageData.manifest.conversations.size
                                )
                            )
                        } catch (error: Throwable) {
                            send(
                                Event.ImportFailed(
                                    error.message ?: error.toString()
                                )
                            )
                        }
                    }
                }
            }
        }
    }

    companion object {
        fun transition(snapshot: Snapshot, event: Event): Transition {
            var next = snapshot
            var effect: Effect? = null
            when (event) {
                Event.ExportRequested -> {
                    next = next.copy(
                        state = State.Exporting,
                        errorMessage = null
                    )
                    effect = Effect.Export
                }
                is Event.ImportRequested -> {
                    next = next.copy(
                        state = State.Importing,
                        errorMessage = null
                    )
                    effect = Effect.Import(event.json)
                }
                is Event.ExportCompleted -> {
                    next = next.copy(
                        state = State.Exported,
                        exported = event.packageData
                    )
                }
                is Event.ExportFailed -> {
                    next = next.copy(
                        state = State.Idle,
                        errorMessage = event.message
                    )
                }
                is Event.ImportCompleted -> {
                    next = next.copy(
                        state = State.Imported,
                        importedConversationCount = event.count
                    )
                }
                is Event.ImportFailed -> {
                    next = next.copy(
                        state = State.Idle,
                        errorMessage = event.message
                    )
                }
                Event.Dismissed -> {
                    next = Snapshot()
                }
            }
            return Transition(next, effect)
        }
    }
}
