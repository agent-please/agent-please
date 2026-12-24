package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.content.Context
import android.net.Uri
import androidx.documentfile.provider.DocumentFile
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

class ConversationStorageMachine(
    private val scope: CoroutineScope,
    private val actors: Actors,
    initialState: State = State.Restoring
) {
    sealed interface State {
        data object Restoring : State
        data object Managed : State
        data object ChoosingWorkingDirectory : State
        data object MigratingToWorkingDirectory : State
        data class WorkingDirectory(val name: String) : State
        data class PermissionRequired(val name: String) : State
        data class RequestingPermission(val name: String) : State
        data object MigratingToManaged : State
        data class ConfirmingManagedReset(val name: String) : State
        data object ResettingManaged : State
    }

    sealed interface Event {
        data object Appeared : Event
        data object WorkingDirectorySelectionRequested : Event
        data class WorkingDirectorySelected(val uri: String) : Event
        data object WorkingDirectoryPermissionRequested : Event
        data object UseManagedRequested : Event
        data object ManagedResetConfirmed : Event
        data object ManagedResetCancelled : Event
        data class RestoreCompleted(
            val location: StorageLocation,
            val store: ConversationStore?
        ) : Event
        data class WorkingDirectoryMigrationCompleted(
            val name: String,
            val store: ConversationStore
        ) : Event
        data class WorkingDirectoryMigrationFailed(
            val message: String
        ) : Event
        data class PermissionCompleted(
            val name: String,
            val store: ConversationStore?
        ) : Event
        data class ManagedMigrationCompleted(
            val store: ConversationStore
        ) : Event
        data class ManagedMigrationFailed(val message: String) : Event
        data class ManagedResetCompleted(
            val store: ConversationStore
        ) : Event
        data class ManagedResetFailed(val message: String) : Event
    }

    sealed interface Effect {
        data object Restore : Effect
        data class MigrateToWorkingDirectory(val uri: String) : Effect
        data class RequestPermission(val name: String) : Effect
        data object MigrateToManaged : Effect
        data object ResetManaged : Effect
    }

    data class StorageLocation(
        val name: String
    )

    data class Snapshot(
        val state: State,
        val location: StorageLocation?,
        val activeStore: ConversationStore?,
        val errorMessage: String?
    )

    data class Transition(
        val snapshot: Snapshot,
        val effect: Effect? = null
    )

    data class Actors(
        val loadLocation: suspend () -> StorageLocation?,
        val saveLocation: suspend (StorageLocation?) -> Unit,
        val loadWorkingDirectory: suspend () -> String?,
        val saveWorkingDirectory: suspend (String) -> Unit,
        val clearWorkingDirectory: suspend () -> Unit,
        val createManagedStore: suspend () -> ConversationStore,
        val createDirectoryStore: suspend (String) -> ConversationStore,
        val requestPermission: suspend (String) -> Boolean
    )

    private val _state = MutableStateFlow(
        Snapshot(initialState, null, null, null)
    )
    val state: StateFlow<Snapshot> = _state.asStateFlow()

    val errorMessage: String?
        get() = _state.value.errorMessage

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.snapshot
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        scope.launch {
            when (effect) {
                Effect.Restore -> {
                    val location = actors.loadLocation()
                    if (location == null) {
                        send(
                            Event.RestoreCompleted(
                                StorageLocation(""),
                                actors.createManagedStore()
                            )
                        )
                    } else {
                        val uri = actors.loadWorkingDirectory()
                        val store = if (uri != null &&
                            actors.requestPermission(uri)
                        ) {
                            actors.createDirectoryStore(uri)
                        } else {
                            null
                        }
                        send(
                            Event.RestoreCompleted(location, store)
                        )
                    }
                }
                is Effect.MigrateToWorkingDirectory -> {
                    val source = actors.createManagedStore()
                    val target = actors.createDirectoryStore(effect.uri)
                    try {
                        val sourceRecords = source.exportAll()
                        val targetRecords = target.exportAll()
                        val merged = LinkedHashMap<String, ConversationRecord>()
                        targetRecords.forEach {
                            merged["${it.userId}:${it.id}"] = it
                        }
                        sourceRecords.forEach { record ->
                            val key = "${record.userId}:${record.id}"
                            val existing = merged[key]
                            if (existing == null ||
                                existing.updatedAt <= record.updatedAt
                            ) {
                                merged[key] = record
                            }
                        }
                        val records = merged.values.toList()
                        target.replaceAll(records)
                        if (target.exportAll().size != records.size) {
                            error("The working folder could not be verified.")
                        }
                        actors.saveWorkingDirectory(effect.uri)
                        val name = effect.uri.substringAfterLast('/')
                            .ifEmpty { "Working folder" }
                        actors.saveLocation(StorageLocation(name))
                        source.replaceAll(emptyList())
                        send(
                            Event.WorkingDirectoryMigrationCompleted(
                                name,
                                target
                            )
                        )
                    } catch (error: Throwable) {
                        send(
                            Event.WorkingDirectoryMigrationFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
                }
                is Effect.RequestPermission -> {
                    val uri = actors.loadWorkingDirectory()
                    if (uri != null && actors.requestPermission(uri)) {
                        send(
                            Event.PermissionCompleted(
                                effect.name,
                                actors.createDirectoryStore(uri)
                            )
                        )
                    } else {
                        send(
                            Event.PermissionCompleted(
                                effect.name,
                                null
                            )
                        )
                    }
                }
                Effect.MigrateToManaged -> {
                    val source = _state.value.activeStore
                    val managed = actors.createManagedStore()
                    if (source == null) {
                        send(
                            Event.ManagedMigrationFailed(
                                "The working folder is not available."
                            )
                        )
                    } else {
                        try {
                            val sourceRecords = source.exportAll()
                            val managedRecords = managed.exportAll()
                            val merged = LinkedHashMap<String, ConversationRecord>()
                            managedRecords.forEach {
                                merged["${it.userId}:${it.id}"] = it
                            }
                            sourceRecords.forEach { record ->
                                val key = "${record.userId}:${record.id}"
                                val existing = merged[key]
                                if (existing == null ||
                                    existing.updatedAt <= record.updatedAt
                                ) {
                                    merged[key] = record
                                }
                            }
                            val records = merged.values.toList()
                            managed.replaceAll(records)
                            if (managed.exportAll().size != records.size) {
                                error("Managed storage could not be verified.")
                            }
                            actors.saveLocation(null)
                            actors.clearWorkingDirectory()
                            send(
                                Event.ManagedMigrationCompleted(managed)
                            )
                        } catch (error: Throwable) {
                            send(
                                Event.ManagedMigrationFailed(
                                    error.message ?: error.toString()
                                )
                            )
                        }
                    }
                }
                Effect.ResetManaged -> {
                    actors.saveLocation(null)
                    actors.clearWorkingDirectory()
                    send(
                        Event.ManagedResetCompleted(
                            actors.createManagedStore()
                        )
                    )
                }
            }
        }
    }

    companion object {
        fun transition(snapshot: Snapshot, event: Event): Transition {
            var next = snapshot
            var effect: Effect? = null
            when (event) {
                Event.Appeared -> {
                    next = next.copy(state = State.Restoring)
                    effect = Effect.Restore
                }
                is Event.RestoreCompleted -> {
                    next = when {
                        event.location.name.isEmpty() ->
                            next.copy(
                                state = State.Managed,
                                location = null,
                                activeStore = event.store,
                                errorMessage = null
                            )
                        event.store == null ->
                            next.copy(
                                state = State.PermissionRequired(
                                    event.location.name
                                ),
                                location = event.location,
                                activeStore = null,
                                errorMessage =
                                    "Reconnect the working folder to continue."
                            )
                        else ->
                            next.copy(
                                state = State.WorkingDirectory(
                                    event.location.name
                                ),
                                location = event.location,
                                activeStore = event.store,
                                errorMessage = null
                            )
                    }
                }
                Event.WorkingDirectorySelectionRequested -> {
                    next = next.copy(
                        state = State.ChoosingWorkingDirectory
                    )
                }
                is Event.WorkingDirectorySelected -> {
                    next = next.copy(
                        state = State.MigratingToWorkingDirectory
                    )
                    effect = Effect.MigrateToWorkingDirectory(event.uri)
                }
                is Event.WorkingDirectoryMigrationCompleted -> {
                    next = next.copy(
                        state = State.WorkingDirectory(event.name),
                        location = StorageLocation(event.name),
                        activeStore = event.store,
                        errorMessage = null
                    )
                }
                is Event.WorkingDirectoryMigrationFailed -> {
                    next = next.copy(
                        state = State.Managed,
                        location = null,
                        activeStore = null,
                        errorMessage = event.message
                    )
                }
                Event.WorkingDirectoryPermissionRequested -> {
                    val name = when (val state = next.state) {
                        is State.PermissionRequired -> state.name
                        is State.RequestingPermission -> state.name
                        else -> next.location?.name ?: "Working folder"
                    }
                    next = next.copy(
                        state = State.RequestingPermission(name)
                    )
                    effect = Effect.RequestPermission(name)
                }
                is Event.PermissionCompleted -> {
                    next = if (event.store == null) {
                        next.copy(
                            state = State.PermissionRequired(event.name),
                            activeStore = null,
                            errorMessage =
                                "Read and write access is required."
                        )
                    } else {
                        next.copy(
                            state = State.WorkingDirectory(event.name),
                            location = StorageLocation(event.name),
                            activeStore = event.store,
                            errorMessage = null
                        )
                    }
                }
                Event.UseManagedRequested -> {
                    next = when (val state = next.state) {
                        is State.WorkingDirectory -> {
                            next.copy(state = State.MigratingToManaged)
                        }
                        is State.PermissionRequired -> {
                            next.copy(
                                state = State.ConfirmingManagedReset(
                                    state.name
                                )
                            )
                        }
                        else -> next
                    }
                    if (next.state is State.MigratingToManaged) {
                        effect = Effect.MigrateToManaged
                    }
                }
                Event.ManagedResetConfirmed -> {
                    next = next.copy(state = State.ResettingManaged)
                    effect = Effect.ResetManaged
                }
                Event.ManagedResetCancelled -> {
                    val name = (next.state as? State.ConfirmingManagedReset)
                        ?.name
                        ?: next.location?.name
                        ?: "Working folder"
                    next = next.copy(
                        state = State.PermissionRequired(name)
                    )
                }
                is Event.ManagedMigrationCompleted -> {
                    next = next.copy(
                        state = State.Managed,
                        location = null,
                        activeStore = event.store,
                        errorMessage = null
                    )
                }
                is Event.ManagedMigrationFailed -> {
                    next = next.copy(
                        state = State.WorkingDirectory(
                            next.location?.name ?: "Working folder"
                        ),
                        errorMessage = event.message
                    )
                }
                is Event.ManagedResetCompleted -> {
                    next = next.copy(
                        state = State.Managed,
                        location = null,
                        activeStore = event.store,
                        errorMessage = null
                    )
                }
                is Event.ManagedResetFailed -> {
                    next = next.copy(
                        state = State.PermissionRequired(
                            next.location?.name ?: "Working folder"
                        ),
                        errorMessage = event.message
                    )
                }
            }
            return Transition(next, effect)
        }
    }
}

fun liveConversationStorageActors(
    context: Context
): ConversationStorageMachine.Actors {
    val preferences = context.getSharedPreferences(
        "agent_please_storage",
        Context.MODE_PRIVATE
    )
    return ConversationStorageMachine.Actors(
        loadLocation = {
            preferences.getString("working_directory_name", null)
                ?.let { ConversationStorageMachine.StorageLocation(it) }
        },
        saveLocation = { location ->
            if (location == null) {
                preferences.edit().remove("working_directory_name").apply()
            } else {
                preferences.edit()
                    .putString("working_directory_name", location.name)
                    .apply()
            }
        },
        loadWorkingDirectory = {
            preferences.getString("working_directory_uri", null)
        },
        saveWorkingDirectory = { uri ->
            preferences.edit()
                .putString("working_directory_uri", uri)
                .apply()
        },
        clearWorkingDirectory = {
            preferences.edit().remove("working_directory_uri").apply()
        },
        createManagedStore = {
            ManagedConversationStore(context)
        },
        createDirectoryStore = { uri ->
            val root = DocumentFile.fromTreeUri(
                context,
                Uri.parse(uri)
            ) ?: error("The working folder is unavailable.")
            DirectoryConversationStore.withContentResolver(
                context.contentResolver
            )
            DirectoryConversationStore(root)
        },
        requestPermission = { uri ->
            val parsedUri = Uri.parse(uri)
            val persisted = context.contentResolver
                .persistedUriPermissions
                .any {
                    it.uri == parsedUri && it.isReadPermission &&
                        it.isWritePermission
                }
            if (persisted) {
                true
            } else {
                try {
                    context.contentResolver.takePersistableUriPermission(
                        parsedUri,
                        android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    )
                    true
                } catch (_: SecurityException) {
                    false
                }
            }
        }
    )
}
