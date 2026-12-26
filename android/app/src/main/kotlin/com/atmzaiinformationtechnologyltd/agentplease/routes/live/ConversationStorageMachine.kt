package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.documentfile.provider.DocumentFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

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
        data class ArtifactRequested(val call: LiveToolCall, val conversation: ConversationRecord,
            val respond: (LiveToolResponse) -> Unit) : Event
        data object ArtifactPickerRequested : Event
        data object ArtifactPickerUnavailable : Event
        data class ArtifactFolderSelected(val uri: String?) : Event
        data object ArtifactDeclined : Event
        data class ArtifactConversationEnded(val conversationIdentifier: String) : Event
        data class ArtifactCompleted(val request: ArtifactRequest, val outcome: ArtifactOutcome) : Event
    }

    sealed interface Effect {
        data object Restore : Effect
        data class MigrateToWorkingDirectory(val uri: String) : Effect
        data class RequestPermission(val name: String) : Effect
        data object MigrateToManaged : Effect
        data object ResetManaged : Effect
        data class WriteArtifact(val request: ArtifactRequest, val store: ConversationStore) : Effect
        data class ResolveArtifact(val request: ArtifactRequest, val outcome: ArtifactOutcome) : Effect
        data class ResolveArtifactCall(val call: LiveToolCall, val respond: (LiveToolResponse) -> Unit,
            val outcome: ArtifactOutcome) : Effect
        data object StopArtifact : Effect
    }

    data class ArtifactRequest(
        val call: LiveToolCall,
        val conversation: ConversationRecord,
        val filename: String,
        val content: String,
        val respond: (LiveToolResponse) -> Unit
    ) {
        val operation: ArtifactOperation
            get() = if (call.name == UPDATE_ARTIFACT_TOOL_NAME) ArtifactOperation.Update else ArtifactOperation.Create
    }

    enum class ArtifactOperation(val successStatus: String) {
        Create("saved"),
        Update("updated")
    }

    sealed interface ArtifactState {
        data object Idle : ArtifactState
        data class WaitingForStorage(val request: ArtifactRequest) : ArtifactState
        data class NeedsFolder(val request: ArtifactRequest, val reconnect: Boolean) : ArtifactState
        data class Picking(val request: ArtifactRequest) : ArtifactState
        data object AbandonedPicker : ArtifactState
        data class Migrating(val request: ArtifactRequest) : ArtifactState
        data class Writing(val request: ArtifactRequest) : ArtifactState
    }

    sealed interface ArtifactOutcome {
        data class Written(val path: String, val operation: ArtifactOperation) : ArtifactOutcome
        data object Cancelled : ArtifactOutcome
        data class Failed(val message: String) : ArtifactOutcome
        data object PermissionLost : ArtifactOutcome

        val responseJson: String
            get() = when (this) {
                is Written -> """{"status":"${operation.successStatus}","path":${JsonPrimitive(path)}}"""
                Cancelled -> """{"status":"cancelled"}"""
                is Failed -> """{"status":"error","error":${JsonPrimitive(message)}}"""
                PermissionLost -> error("Permission loss requires a new folder grant.")
            }
    }

    data class StorageLocation(
        val name: String
    )

    data class Snapshot(
        val state: State,
        val location: StorageLocation?,
        val activeStore: ConversationStore?,
        val errorMessage: String?,
        val artifact: ArtifactState = ArtifactState.Idle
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
        val readWorkingDirectoryName: suspend (String) -> String?,
        val requestPermission: suspend (String) -> Boolean,
        val writeArtifact: suspend (ConversationStore, ConversationRecord, String, String, ArtifactOperation) -> String =
            { _, _, _, _, _ -> error("Artifact storage is unavailable.") }
    )

    private val _state = MutableStateFlow(
        Snapshot(initialState, null, null, null)
    )
    val state: StateFlow<Snapshot> = _state.asStateFlow()
    private var artifactJob: Job? = null

    val errorMessage: String?
        get() = _state.value.errorMessage

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.snapshot
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        when (effect) {
            is Effect.WriteArtifact -> {
                artifactJob = scope.launch {
                    val outcome = try {
                        val request = effect.request
                        ArtifactOutcome.Written(
                            actors.writeArtifact(effect.store, request.conversation, request.filename, request.content, request.operation),
                            request.operation
                        )
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: SecurityException) {
                        ArtifactOutcome.PermissionLost
                    } catch (error: Exception) {
                        ArtifactOutcome.Failed(error.message ?: "Could not write the artifact.")
                    }
                    artifactJob = null
                    send(Event.ArtifactCompleted(effect.request, outcome))
                }
                return
            }
            is Effect.ResolveArtifact -> {
                val call = effect.request.call
                effect.request.respond(LiveToolResponse(call.name, call.callId, call.contentId, effect.outcome.responseJson))
                return
            }
            is Effect.ResolveArtifactCall -> {
                val call = effect.call
                effect.respond(LiveToolResponse(call.name, call.callId, call.contentId, effect.outcome.responseJson))
                return
            }
            Effect.StopArtifact -> {
                artifactJob?.cancel()
                artifactJob = null
                return
            }
            else -> Unit
        }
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
                        if (uri != null &&
                            actors.requestPermission(uri)
                        ) {
                            val store = actors.createDirectoryStore(uri)
                            val refreshedLocation = StorageLocation(
                                actors.readWorkingDirectoryName(uri) ?: "Working folder"
                            )
                            if (refreshedLocation != location) {
                                actors.saveLocation(refreshedLocation)
                            }
                            send(Event.RestoreCompleted(refreshedLocation, store))
                        } else {
                            send(Event.RestoreCompleted(location, null))
                        }
                    }
                }
                is Effect.MigrateToWorkingDirectory -> {
                    try {
                        check(actors.requestPermission(effect.uri)) { "Read and write access is required." }
                        val source = actors.createManagedStore()
                        val target = actors.createDirectoryStore(effect.uri)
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
                        val restoredRecords = target.exportAll().associateBy { it.userId to it.id }
                        if (restoredRecords.size != records.size || records.any { record ->
                            restoredRecords[record.userId to record.id]?.messages != record.messages
                        }) {
                            error("The working folder could not be verified.")
                        }
                        actors.saveWorkingDirectory(effect.uri)
                        val name = actors.readWorkingDirectoryName(effect.uri)
                            ?: "Working folder"
                        actors.saveLocation(StorageLocation(name))
                        source.replaceAll(emptyList())
                        send(
                            Event.WorkingDirectoryMigrationCompleted(
                                name,
                                target
                            )
                        )
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Exception) {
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
                        val name = actors.readWorkingDirectoryName(uri) ?: "Working folder"
                        actors.saveLocation(StorageLocation(name))
                        send(
                            Event.PermissionCompleted(
                                name,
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
        const val ARTIFACT_TOOL_NAME = "save_artifact"
        const val UPDATE_ARTIFACT_TOOL_NAME = "update_artifact"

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
                    val location = next.location
                    next = next.copy(state = when {
                        location == null -> State.Managed
                        next.activeStore == null -> State.PermissionRequired(location.name)
                        else -> State.WorkingDirectory(location.name)
                    }, errorMessage = event.message)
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
                is Event.ArtifactRequested -> {
                    val arguments = event.call.arguments()
                    val filename = (arguments?.get("filename") as? JsonPrimitive)
                        ?.takeIf { it.isString }?.contentOrNull
                    val content = (arguments?.get("content") as? JsonPrimitive)
                        ?.takeIf { it.isString }?.contentOrNull
                    if (filename == null || filename.isBlank() || filename == "." || filename == ".." ||
                        filename.any { it == '/' || it == '\\' || it == ':' || it.isISOControl() } || content == null
                    ) {
                        effect = Effect.ResolveArtifactCall(event.call, event.respond,
                            ArtifactOutcome.Failed("Provide a filename without a path and text content."))
                    } else if (next.artifact != ArtifactState.Idle) {
                        effect = Effect.ResolveArtifactCall(event.call, event.respond,
                            ArtifactOutcome.Failed("Another artifact operation is already in progress."))
                    } else {
                        next = next.copy(artifact = ArtifactState.WaitingForStorage(
                            ArtifactRequest(event.call, event.conversation, filename, content, event.respond)
                        ))
                    }
                }
                Event.ArtifactPickerRequested -> {
                    val prompt = next.artifact as? ArtifactState.NeedsFolder
                    if (prompt != null) next = next.copy(artifact = ArtifactState.Picking(prompt.request))
                }
                Event.ArtifactPickerUnavailable -> {
                    val picking = next.artifact as? ArtifactState.Picking
                    if (picking != null) {
                        next = next.copy(artifact = ArtifactState.Idle)
                        effect = Effect.ResolveArtifact(picking.request,
                            ArtifactOutcome.Failed("The Android folder picker is unavailable."))
                    }
                }
                is Event.ArtifactFolderSelected -> when (val artifact = next.artifact) {
                    is ArtifactState.Picking -> {
                        if (event.uri == null) {
                            next = next.copy(artifact = ArtifactState.Idle)
                            effect = Effect.ResolveArtifact(artifact.request, ArtifactOutcome.Cancelled)
                        } else {
                            next = next.copy(state = State.MigratingToWorkingDirectory,
                                artifact = ArtifactState.Migrating(artifact.request))
                            effect = Effect.MigrateToWorkingDirectory(event.uri)
                        }
                    }
                    ArtifactState.AbandonedPicker -> next = next.copy(artifact = ArtifactState.Idle)
                    else -> Unit
                }
                Event.ArtifactDeclined -> {
                    val prompt = next.artifact as? ArtifactState.NeedsFolder
                    if (prompt != null) {
                        next = next.copy(artifact = ArtifactState.Idle)
                        effect = Effect.ResolveArtifact(prompt.request, ArtifactOutcome.Cancelled)
                    }
                }
                is Event.ArtifactConversationEnded -> {
                    val artifact = next.artifact
                    val request = when (artifact) {
                        is ArtifactState.WaitingForStorage -> artifact.request
                        is ArtifactState.NeedsFolder -> artifact.request
                        is ArtifactState.Picking -> artifact.request
                        is ArtifactState.Migrating -> artifact.request
                        is ArtifactState.Writing -> artifact.request
                        ArtifactState.Idle, ArtifactState.AbandonedPicker -> null
                    }
                    if (request?.conversation?.id == event.conversationIdentifier) {
                        next = next.copy(artifact = if (artifact is ArtifactState.Picking)
                            ArtifactState.AbandonedPicker else ArtifactState.Idle)
                        if (artifact is ArtifactState.Writing) effect = Effect.StopArtifact
                    }
                }
                is Event.ArtifactCompleted -> {
                    val writing = next.artifact as? ArtifactState.Writing
                    if (writing?.request === event.request) {
                        if (event.outcome == ArtifactOutcome.PermissionLost) {
                            next = next.copy(
                                state = State.PermissionRequired(next.location?.name ?: "Working folder"),
                                activeStore = null,
                                artifact = ArtifactState.NeedsFolder(event.request, reconnect = true)
                            )
                        } else {
                            next = next.copy(artifact = ArtifactState.Idle)
                            effect = Effect.ResolveArtifact(event.request, event.outcome)
                        }
                    }
                }
            }
            val pending = when (val artifact = next.artifact) {
                is ArtifactState.WaitingForStorage -> artifact.request
                is ArtifactState.Migrating -> artifact.request.takeIf {
                    event is Event.WorkingDirectoryMigrationCompleted || event is Event.WorkingDirectoryMigrationFailed
                }
                else -> null
            }
            if (pending != null && effect == null) {
                when {
                    event is Event.WorkingDirectoryMigrationFailed -> {
                        next = next.copy(artifact = ArtifactState.Idle)
                        effect = Effect.ResolveArtifact(pending, ArtifactOutcome.Failed(event.message))
                    }
                    next.state is State.WorkingDirectory && next.activeStore != null -> {
                        effect = Effect.WriteArtifact(pending, requireNotNull(next.activeStore))
                        next = next.copy(artifact = ArtifactState.Writing(pending))
                    }
                    next.state is State.Managed || next.state is State.PermissionRequired -> {
                        next = next.copy(artifact = ArtifactState.NeedsFolder(
                            pending, reconnect = next.state is State.PermissionRequired
                        ))
                    }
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
        readWorkingDirectoryName = { uri ->
            DocumentFile.fromTreeUri(context, Uri.parse(uri))
                ?.name?.takeIf { it.isNotBlank() }
                .also { name ->
                    if (name == null) {
                        Log.w("ConversationStorage", "The document provider did not return a folder name.")
                    }
                }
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
        },
        writeArtifact = { store, conversation, filename, content, operation ->
            withContext(Dispatchers.IO) {
                checkNotNull(store as? DirectoryConversationStore) { "The working folder is unavailable." }
                    .writeArtifact(conversation, filename, content, operation)
            }
        }
    )
}
