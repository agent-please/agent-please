package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.content.Context
import android.net.Uri
import androidx.documentfile.provider.DocumentFile
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

class FolderSharingMachine(
    private val scope: CoroutineScope,
    private val actors: Actors,
    private val onToolResponse: (LiveToolResponse) -> Unit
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
        data object ShareRequested : Event
        data class FolderPicked(val uri: String) : Event
        data class PickerFailed(val message: String) : Event
        data object PermissionCompleted : Event
        data class PermissionFailed(val message: String) : Event
        data class Released(val shareId: String) : Event
        data object ConversationEnded : Event
        data class ToolCallReceived(val call: LiveToolCall) : Event
        data object ToolCompleted : Event
        data class ToolFailed(val message: String) : Event
    }

    sealed interface Effect {
        data object PickFolder : Effect
        data class PersistGrant(val uri: String) : Effect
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
        val pickFolder: suspend () -> String?,
        val persistGrant: suspend (String) -> Boolean,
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
                Effect.PickFolder -> {
                    try {
                        val uri = actors.pickFolder()
                        if (uri == null) {
                            send(Event.PickerFailed("Folder selection cancelled."))
                        } else {
                            send(Event.FolderPicked(uri))
                        }
                    } catch (error: Throwable) {
                        send(
                            Event.PickerFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
                }
                is Effect.PersistGrant -> {
                    try {
                        if (actors.persistGrant(effect.uri)) {
                            _state.value = _state.value.copy(
                                pendingTreeUri = effect.uri
                            )
                            send(Event.PermissionCompleted)
                        } else {
                            send(
                                Event.PermissionFailed(
                                    "Read and write access is required."
                                )
                            )
                        }
                    } catch (error: Throwable) {
                        send(
                            Event.PermissionFailed(
                                error.message ?: error.toString()
                            )
                        )
                    }
                }
                is Effect.ExecuteTool -> {
                    val response = actors.executeTool(
                        effect.call,
                        effect.grants
                    )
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
                Event.ShareRequested -> {
                    effect = Effect.PickFolder
                }
                is Event.FolderPicked -> {
                    next = next.copy(pendingTreeUri = event.uri)
                    effect = Effect.PersistGrant(event.uri)
                }
                is Event.PickerFailed -> {
                    next = next.copy(errorMessage = event.message)
                }
                Event.PermissionCompleted -> {
                    val treeUri = next.pendingTreeUri
                    next = if (treeUri == null) {
                        next.copy(
                            errorMessage = "The shared folder is unavailable."
                        )
                    } else {
                        next.copy(
                            grants = next.grants + ActiveGrant(
                                folder = SharedFolder(
                                    id = "folder-${java.util.UUID.randomUUID()}",
                                    name = treeUri.substringAfterLast('/')
                                ),
                                treeUri = treeUri
                            ),
                            pendingTreeUri = null,
                            errorMessage = null
                        )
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

fun liveFolderSharingActors(
    context: Context,
    pickFolder: suspend () -> String?
): FolderSharingMachine.Actors {
    val resolver = context.applicationContext.contentResolver
    return FolderSharingMachine.Actors(
        pickFolder = pickFolder,
        persistGrant = { uri ->
            resolver.takePersistableUriPermission(
                Uri.parse(uri),
                android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            true
        },
        executeTool = { call, grants ->
            val arguments = call.fileArguments()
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
                    if (components.any {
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
                        var target: DocumentFile = tree
                        for (component in components) {
                            val next: DocumentFile = target.findFile(component)
                                ?: target.createDirectory(component)
                                ?: error(
                                    "Could not create directory $component"
                                )
                            target = next
                        }
                        val targetName = target.name ?: ""
                        when (call.name) {
                            "list_files" -> {
                                val entries = target.listFiles().map {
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
                                    .openInputStream(target.uri)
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
                                    val parent = target
                                        .parentFile
                                        ?: tree
                                    val file = parent.findFile(
                                        targetName
                                    ) ?: parent.createFile(
                                        "application/octet-stream",
                                        targetName.ifEmpty { "file" }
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
                                        resolver.openOutputStream(
                                            file.uri,
                                            "wt"
                                        )?.bufferedWriter()?.use {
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
                                target.createDirectory(
                                    components.lastOrNull() ?: "directory"
                                )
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
                                target.delete()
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

private data class LiveToolArguments(
    val shareId: String = "",
    val path: String? = null,
    val content: String? = null
)

private fun LiveToolCall.fileArguments(): LiveToolArguments =
    runCatching {
        Json.decodeFromString<LiveToolArguments>(argumentsJson)
    }.getOrDefault(LiveToolArguments())