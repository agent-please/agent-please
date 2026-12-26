package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.content.Context
import android.net.Uri
import androidx.documentfile.provider.DocumentFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

class FolderSharingMachine(
    private val scope: CoroutineScope,
    private val actors: Actors,
    private val onToolResponse: (LiveToolResponse) -> Unit,
    private val onFolderShared: (SharedFolder) -> Unit
) {
    data class SharedFolder(
        val id: String,
        val name: String
    )

    data class ActiveGrant(
        val folder: SharedFolder,
        val treeUri: String
    )

    data class Snapshot(
        val grants: List<ActiveGrant> = emptyList(),
        val pendingTreeUri: String? = null,
        val errorMessage: String? = null,
        val operationCount: Int = 0
    )

    sealed interface Event {
        data class FolderPicked(val uri: String) : Event
        data class PickerFailed(val message: String) : Event
        data class PermissionCompleted(val grant: ActiveGrant) : Event
        data class PermissionFailed(val message: String) : Event
        data class Released(val shareId: String) : Event
        data object ConversationEnded : Event
        data class ToolCallReceived(val call: LiveToolCall) : Event
        data object ToolCompleted : Event
        data class ToolFailed(val message: String) : Event
    }

    sealed interface Effect {
        data class PersistGrant(val uri: String) : Effect
        data class AnnounceGrant(val folder: SharedFolder) : Effect
        data class ExecuteTool(
            val call: LiveToolCall,
            val grants: List<ActiveGrant>
        ) : Effect
    }

    data class Transition(
        val snapshot: Snapshot,
        val effect: Effect? = null
    )

    data class Actors(
        val readGrantedFolderName: suspend (String) -> String,
        val executeTool: suspend (LiveToolCall, List<ActiveGrant>) -> JsonObject
    )

    private val _state = MutableStateFlow(
        Snapshot()
    )
    val state: StateFlow<Snapshot> = _state.asStateFlow()

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.snapshot
        transition.effect?.let(::run)
    }

    private fun run(effect: Effect) {
        scope.launch {
            when (effect) {
                is Effect.PersistGrant -> {
                    try {
                        val name = actors.readGrantedFolderName(effect.uri)
                        send(Event.PermissionCompleted(ActiveGrant(
                            SharedFolder("folder-${java.util.UUID.randomUUID()}", name),
                            effect.uri
                        )))
                    } catch (cancellation: CancellationException) {
                        throw cancellation
                    } catch (error: IllegalStateException) {
                        send(Event.PermissionFailed(error.message ?: error.toString()))
                    } catch (error: SecurityException) {
                        send(
                            Event.PermissionFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
                }
                is Effect.AnnounceGrant -> {
                    if (_state.value.grants.any { it.folder == effect.folder }) {
                        onFolderShared(effect.folder)
                    }
                }
                is Effect.ExecuteTool -> {
                    val response = try {
                        actors.executeTool(effect.call, effect.grants)
                    } catch (error: Exception) {
                        if (error is CancellationException) throw error
                        buildJsonObject {
                            put("status", JsonPrimitive("error"))
                            put("error", JsonPrimitive(error.message ?: error.toString()))
                        }
                    }
                    if (response["status"]?.toString()
                        ?.trim('"') == "ok"
                    ) {
                        send(Event.ToolCompleted)
                    } else {
                        send(
                            Event.ToolFailed(
                                response["error"]?.toString()
                                    ?.trim('"')
                                    ?: "The file operation failed."
                            )
                        )
                    }
                    onToolResponse(
                        LiveToolResponse(
                            name = effect.call.name,
                            callId = effect.call.callId,
                            contentId = effect.call.contentId,
                            responseJson = response.toString()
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
                is Event.FolderPicked -> {
                    next = next.copy(pendingTreeUri = event.uri)
                    effect = Effect.PersistGrant(event.uri)
                }
                is Event.PickerFailed -> {
                    next = next.copy(errorMessage = event.message)
                }
                is Event.PermissionCompleted -> {
                    if (next.pendingTreeUri == event.grant.treeUri) {
                        next = next.copy(
                            grants = next.grants + event.grant,
                            pendingTreeUri = null,
                            errorMessage = null
                        )
                        effect = Effect.AnnounceGrant(event.grant.folder)
                    }
                }
                is Event.PermissionFailed -> {
                    next = next.copy(
                        pendingTreeUri = null,
                        errorMessage = event.message
                    )
                }
                is Event.Released -> {
                    next = next.copy(
                        grants = next.grants.filterNot {
                            it.folder.id == event.shareId
                        }
                    )
                }
                Event.ConversationEnded -> {
                    next = Snapshot()
                }
                is Event.ToolCallReceived -> {
                    effect = Effect.ExecuteTool(event.call, next.grants)
                }
                Event.ToolCompleted -> {
                    next = next.copy(
                        operationCount = next.operationCount + 1,
                        errorMessage = null
                    )
                }
                is Event.ToolFailed -> {
                    next = next.copy(errorMessage = event.message)
                }
            }
            return Transition(next, effect)
        }
    }
}

fun liveFolderSharingActors(context: Context): FolderSharingMachine.Actors {
    val resolver = context.applicationContext.contentResolver
    return FolderSharingMachine.Actors(
        readGrantedFolderName = { uri ->
            val directory = DocumentFile.fromTreeUri(context, Uri.parse(uri))
            check(directory != null && directory.canRead() && directory.canWrite()) {
                "Read and write access to the shared folder is required."
            }
            directory.name?.takeIf { it.isNotBlank() }
                ?: error("The document provider did not return a folder name.")
        },
        executeTool = executeTool@ { call, grants ->
            val arguments = Json.decodeFromString<LiveToolArguments>(call.argumentsJson)
            val shareId = arguments.shareId
            val grant = grants.firstOrNull {
                it.folder.id == shareId
            }
            if (grant == null) {
                buildJsonObject {
                    put("status", JsonPrimitive("error"))
                    put(
                        "error",
                        JsonPrimitive(
                            "The requested folder is not shared."
                        )
                    )
                }
            } else {
                val treeUri = grant.treeUri
                val tree = DocumentFile.fromTreeUri(
                    context.applicationContext,
                    Uri.parse(treeUri)
                )
                if (tree == null) {
                    buildJsonObject {
                        put("status", JsonPrimitive("error"))
                        put(
                            "error",
                            JsonPrimitive(
                                "The shared folder is unavailable."
                            )
                        )
                    }
                } else {
                    val path = arguments.path ?: ""
                    val components = path.split('/')
                        .filter { it.isNotBlank() }
                    if (path.startsWith('/') || (components.isEmpty() && call.name != "list_files") || components.any {
                        it == "." || it == ".." || it.contains('\\')
                    }
                    ) {
                        buildJsonObject {
                            put("status", JsonPrimitive("error"))
                            put(
                                "error",
                                JsonPrimitive(
                                    "The path must stay inside the shared folder."
                                )
                            )
                        }
                    } else {
                        var parent: DocumentFile = tree
                        for (component in components.dropLast(1)) {
                            val directory = parent.findFile(component)
                            if (directory?.isDirectory != true) {
                                return@executeTool buildJsonObject {
                                    put("status", JsonPrimitive("error"))
                                    put("error", JsonPrimitive("The parent directory does not exist."))
                                }
                            }
                            parent = directory
                        }
                        val targetName = components.lastOrNull().orEmpty()
                        val target = if (components.isEmpty()) tree else parent.findFile(targetName)
                        if ((call.name == "list_files" && target?.isDirectory != true) ||
                            (call.name == "read_file" && target?.isFile != true) ||
                            (call.name == "delete_path" && target == null)
                        ) {
                            return@executeTool buildJsonObject {
                                put("status", JsonPrimitive("error"))
                                put("error", JsonPrimitive("The requested file or directory was not found."))
                            }
                        }
                        when (call.name) {
                            "list_files" -> {
                                val entries = requireNotNull(target).listFiles().map {
                                    buildJsonObject {
                                        put(
                                            "name",
                                            JsonPrimitive(it.name ?: "")
                                        )
                                        put(
                                            "kind",
                                            JsonPrimitive(
                                                if (it.isDirectory) {
                                                    "directory"
                                                } else {
                                                    "file"
                                                }
                                            )
                                        )
                                    }
                                }
                                buildJsonObject {
                                    put("status", JsonPrimitive("ok"))
                                    put(
                                        "shareId",
                                        JsonPrimitive(grant.folder.id)
                                    )
                                    put("path", JsonPrimitive(path))
                                    put(
                                        "entries",
                                        kotlinx.serialization.json.JsonArray(
                                            entries
                                        )
                                    )
                                }
                            }
                            "read_file" -> {
                                val content = resolver
                                    .openInputStream(requireNotNull(target).uri)
                                    ?.bufferedReader()
                                    ?.use { it.readText() }
                                if (content == null) {
                                    buildJsonObject {
                                        put(
                                            "status",
                                            JsonPrimitive("error")
                                        )
                                        put(
                                            "error",
                                            JsonPrimitive(
                                                "The file could not be read."
                                            )
                                        )
                                    }
                                } else {
                                    buildJsonObject {
                                        put(
                                            "status",
                                            JsonPrimitive("ok")
                                        )
                                        put(
                                            "shareId",
                                            JsonPrimitive(grant.folder.id)
                                        )
                                        put("path", JsonPrimitive(path))
                                        put(
                                            "content",
                                            JsonPrimitive(content)
                                        )
                                    }
                                }
                            }
                            "write_file" -> {
                                val content = arguments.content
                                if (content == null) {
                                    buildJsonObject {
                                        put(
                                            "status",
                                            JsonPrimitive("error")
                                        )
                                        put(
                                            "error",
                                            JsonPrimitive(
                                                "Text content is required."
                                            )
                                        )
                                    }
                                } else {
                                    val file = target ?: parent.createFile(
                                        "application/octet-stream",
                                        targetName
                                    )
                                    if (file == null) {
                                        buildJsonObject {
                                            put(
                                                "status",
                                                JsonPrimitive("error")
                                            )
                                            put(
                                                "error",
                                                JsonPrimitive(
                                                    "The file could not be created."
                                                )
                                            )
                                        }
                                    } else {
                                        val stream = resolver.openOutputStream(
                                            file.uri,
                                            "wt"
                                        ) ?: error("The file could not be opened for writing.")
                                        stream.bufferedWriter().use {
                                            it.write(content)
                                        }
                                        buildJsonObject {
                                            put(
                                                "status",
                                                JsonPrimitive("ok")
                                            )
                                            put(
                                                "shareId",
                                                JsonPrimitive(
                                                    grant.folder.id
                                                )
                                            )
                                            put(
                                                "path",
                                                JsonPrimitive(path)
                                            )
                                            put(
                                                "bytesWritten",
                                                JsonPrimitive(
                                                    content.toByteArray().size
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                            "create_directory" -> {
                                check(target?.isDirectory == true || (target == null && parent.createDirectory(targetName) != null)) {
                                    "The directory could not be created."
                                }
                                buildJsonObject {
                                    put("status", JsonPrimitive("ok"))
                                    put(
                                        "shareId",
                                        JsonPrimitive(grant.folder.id)
                                    )
                                    put("path", JsonPrimitive(path))
                                }
                            }
                            "delete_path" -> {
                                check(requireNotNull(target).delete()) { "The item could not be deleted." }
                                buildJsonObject {
                                    put("status", JsonPrimitive("ok"))
                                    put(
                                        "shareId",
                                        JsonPrimitive(grant.folder.id)
                                    )
                                    put("path", JsonPrimitive(path))
                                }
                            }
                            else -> buildJsonObject {
                                put("status", JsonPrimitive("error"))
                                put(
                                    "error",
                                    JsonPrimitive(
                                        "The file tool is not supported."
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }
    )
}

@Serializable
private data class LiveToolArguments(
    val shareId: String,
    val path: String? = null,
    val content: String? = null
)