package com.atmzaiinformationtechnologyltd.agentplease.routes.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atmzaiinformationtechnologyltd.agentplease.R
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationHandoffMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationStorageMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ManagedConversationStore
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.PasskeyUser
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransportActors

@Composable
fun AccountSettingsRoute(
    user: PasskeyUser,
    transportActors: TransportActors,
    onBack: () -> Unit,
    onUserUpdated: (PasskeyUser) -> Unit,
    modifier: Modifier = Modifier,
    onAccountDeleted: () -> Unit = {},
    onBilling: () -> Unit = {},
    storageMachine: ConversationStorageMachine? = null,
    handoffMachine: ConversationHandoffMachine? = null,
    onExportHandoff: () -> Unit = {},
    onImportHandoff: () -> Unit = {},
    onSignOut: () -> Unit = {},
    onLinkDevice: () -> Unit = {},
    isSigningOut: Boolean = false,
    signOutError: String? = null
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val workingDirectoryLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocumentTree()
    ) { uri ->
        uri?.let {
            context.contentResolver.takePersistableUriPermission(
                it,
                android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            storageMachine?.send(
                ConversationStorageMachine.Event.WorkingDirectorySelected(
                    it.toString()
                )
            )
        }
    }
    val handoffExportLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri ->
        val exported = handoffMachine?.state?.value?.exported
        if (uri != null && exported != null) {
            val json = kotlinx.serialization.json.Json.encodeToString(
                ConversationHandoffMachine.Package.serializer(),
                exported
            )
            context.contentResolver.openOutputStream(uri, "wt")
                ?.bufferedWriter()
                ?.use { it.write(json) }
        }
    }
    val handoffImportLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            val json = context.contentResolver
                .openInputStream(uri)
                ?.bufferedReader()
                ?.use { it.readText() }
            if (json != null) {
                handoffMachine?.send(
                    ConversationHandoffMachine.Event.ImportRequested(json)
                )
            }
        }
    }
    val machine = remember(user.id, transportActors) {
        AccountSettingsMachine(
            user = user,
            actors = liveAccountSettingsActors(
                context = context,
                transport = transportActors,
                userId = user.id
            ),
            scope = scope
        )
    }
    val state by machine.state.collectAsStateWithLifecycle()
    AccountSettingsScreen(
        state = state,
        onEvent = machine::send,
        onBack = onBack,
        onUserUpdated = onUserUpdated,
        onAccountDeleted = onAccountDeleted,
        onSignOut = onSignOut,
        onLinkDevice = onLinkDevice,
        isSigningOut = isSigningOut,
        signOutError = signOutError,
        onBilling = onBilling,
        onChooseWorkingDirectory = {
            workingDirectoryLauncher.launch(null)
        },
        storageMachine = storageMachine,
        handoffMachine = handoffMachine,
        onExportHandoff = {
            handoffExportLauncher.launch(
                "agent-please-handoff.json"
            )
        },
        onImportHandoff = {
            handoffImportLauncher.launch(arrayOf("application/json"))
        },
        modifier = modifier
    )
}

@Composable
fun AccountSettingsScreen(
    state: AccountSettingsMachine.State,
    onEvent: (AccountSettingsMachine.Event) -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    onUserUpdated: (PasskeyUser) -> Unit = {},
    onAccountDeleted: () -> Unit = {},
    onBilling: () -> Unit = {},
    onChooseWorkingDirectory: () -> Unit = {},
    storageMachine: ConversationStorageMachine? = null,
    handoffMachine: ConversationHandoffMachine? = null,
    onExportHandoff: () -> Unit = {},
    onImportHandoff: () -> Unit = {},
    onSignOut: () -> Unit = {},
    onLinkDevice: () -> Unit = {},
    isSigningOut: Boolean = false,
    signOutError: String? = null
) {
    val currentUser = when (state) {
        is AccountSettingsMachine.State.Editing -> state.user
        is AccountSettingsMachine.State.Saving -> state.user
        is AccountSettingsMachine.State.NotifyingProvider -> state.user
        is AccountSettingsMachine.State.Saved -> state.user
        is AccountSettingsMachine.State.ConfirmingDeletion -> state.user
        is AccountSettingsMachine.State.Deleting -> state.user
        is AccountSettingsMachine.State.Deleted -> state.user
    }
    var accountName by remember { mutableStateOf(currentUser.name) }
    val uriHandler = LocalUriHandler.current
    val storageStateFlow = storageMachine?.state
    val storageState: ConversationStorageMachine.Snapshot? =
        if (storageStateFlow != null) {
            storageStateFlow.collectAsStateWithLifecycle().value
        } else {
            null
        }
    val handoffState = handoffMachine?.state
        ?.collectAsStateWithLifecycle()?.value
    val isSaving =
        state is AccountSettingsMachine.State.Saving ||
            state is AccountSettingsMachine.State.NotifyingProvider
    val isDeleting =
        state is AccountSettingsMachine.State.Deleting

    LaunchedEffect(state) {
        if (state is AccountSettingsMachine.State.Saved) {
            accountName = state.user.name
            onUserUpdated(state.user)
        }
        if (state is AccountSettingsMachine.State.Deleted) {
            onAccountDeleted()
        }
    }

    var selectedSection by rememberSaveable {
        mutableStateOf<SettingsSection?>(null)
    }
    val visibleSections = SettingsSection.entries.filter { section ->
        section != SettingsSection.Danger ||
            state !is AccountSettingsMachine.State.Deleted
    }
    val displayedSection = if (state is AccountSettingsMachine.State.Deleted) {
        SettingsSection.Account
    } else {
        selectedSection
    }
    BackHandler(enabled = displayedSection != null) {
        if (state is AccountSettingsMachine.State.Deleted) onBack() else selectedSection = null
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .windowInsetsPadding(
                WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
            )
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth()
        ) {
            if (displayedSection != null) {
                IconButton(onClick = {
                    if (state is AccountSettingsMachine.State.Deleted) onBack() else selectedSection = null
                }) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to Settings")
                }
            }
            Text(
                text = displayedSection?.title ?: "Settings",
                style = MaterialTheme.typography.headlineMedium,
                modifier = Modifier.weight(1f).semantics { heading() }
            )
            if (displayedSection == null) {
                TextButton(onClick = onBack) {
                    Text("Done")
                }
            }
        }
        key(displayedSection) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                when (displayedSection) {
                    null -> Column {
                        visibleSections.forEach { section ->
                            ListItem(
                                trailingContent = {
                                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null)
                                },
                                modifier = Modifier.clickable { selectedSection = section }
                            ) { Text(section.title) }
                        }
                    }
                    SettingsSection.Account -> {
                        Image(
                            painter = painterResource(R.drawable.agent_p_account_settings),
                            contentDescription = null,
                            modifier = Modifier
                                .size(112.dp)
                                .align(Alignment.CenterHorizontally)
                        )
                        SettingsSection(title = "Account") {
                            Text(
                                text = "WebAuthn account metadata",
                                style = MaterialTheme.typography.titleMedium
                            )
                            Text(
                                text = "This name is used as both the WebAuthn user.name and " +
                                    "displayName. It does not need to be unique. Saving also asks " +
                                    "supported providers to update the sign-in name for existing " +
                                    "passkeys; a provider may keep its own passkey title.",
                                style = MaterialTheme.typography.bodyMedium
                            )
                            OutlinedTextField(
                                value = accountName,
                                onValueChange = { accountName = it },
                                label = { Text("Account name") },
                                supportingText = {
                                    Text("user.name + user.displayName · no uniqueness required")
                                },
                                singleLine = true,
                                enabled = !isSaving,
                                modifier = Modifier.fillMaxWidth()
                            )
                            if (
                                state is AccountSettingsMachine.State.Editing &&
                                state.errorMessage != null
                            ) {
                                Text(
                                    text = state.errorMessage,
                                    color = MaterialTheme.colorScheme.error,
                                    style = MaterialTheme.typography.bodyMedium
                                )
                            }
                            if (state is AccountSettingsMachine.State.Saved) {
                                Text(
                                    text = "Account details saved. Your passkey provider may " +
                                        "apply the updated sign-in name where supported.",
                                    color = MaterialTheme.colorScheme.primary,
                                    style = MaterialTheme.typography.bodyMedium
                                )
                            }
                            Button(
                                onClick = {
                                    onEvent(
                                        AccountSettingsMachine.Event.SaveRequested(
                                            accountName = accountName
                                        )
                                    )
                                },
                                enabled = !isSaving && !isDeleting,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                if (isSaving) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.width(20.dp)
                                    )
                                    Spacer(modifier = Modifier.width(8.dp))
                                    Text("Saving…")
                                } else {
                                    Text("Save account details")
                                }
                            }
                            Button(
                                onClick = onBilling,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Credits and billing")
                            }
                            if (state is AccountSettingsMachine.State.Deleted) {
                                Text(
                                    text = "Account deleted"
                                        + if (state.localCleanupFailed) {
                                            ". Local conversation history could not be removed."
                                        } else {
                                            "."
                                        },
                                    color = MaterialTheme.colorScheme.primary,
                                    style = MaterialTheme.typography.bodyMedium
                                )
                            }
                        }
                    }
                    SettingsSection.Conversations -> {
                        SettingsSection(title = "Conversations and files") {
                            Text(
                                text = "Conversation storage",
                                style = MaterialTheme.typography.titleMedium
                            )
                            when (val storage = storageState?.state) {
                                null,
                                ConversationStorageMachine.State.Restoring -> {
                                    CircularProgressIndicator()
                                }
                                ConversationStorageMachine.State.Managed -> {
                                    Text(
                                        text = "Conversations are stored in app-managed " +
                                            "storage. No folder permission is needed.",
                                        style = MaterialTheme.typography.bodyMedium
                                    )
                                    Button(
                                        onClick = onChooseWorkingDirectory,
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Choose working folder")
                                    }
                                }
                                ConversationStorageMachine.State.ChoosingWorkingDirectory -> {
                                    CircularProgressIndicator()
                                    Text("Choose a folder for Agent Please conversations.")
                                }
                                ConversationStorageMachine.State.MigratingToWorkingDirectory -> {
                                    CircularProgressIndicator()
                                    Text("Moving conversations into the working folder…")
                                }
                                is ConversationStorageMachine.State.WorkingDirectory -> {
                                    Text(
                                        text = "Conversations are stored in " + storage.name,
                                        style = MaterialTheme.typography.bodyMedium
                                    )
                                    Button(
                                        onClick = {
                                            storageMachine?.send(
                                                ConversationStorageMachine.Event
                                                    .UseManagedRequested
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Move back to managed storage")
                                    }
                                }
                                ConversationStorageMachine.State.MigratingToManaged,
                                ConversationStorageMachine.State.ResettingManaged -> {
                                    CircularProgressIndicator()
                                }
                                is ConversationStorageMachine.State.PermissionRequired -> {
                                    Text(
                                        text = "Reconnect the working folder to continue " +
                                            "using its conversations.",
                                        style = MaterialTheme.typography.bodyMedium
                                    )
                                    Button(
                                        onClick = {
                                            storageMachine?.send(
                                                ConversationStorageMachine.Event
                                                    .WorkingDirectoryPermissionRequested
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Reconnect working folder")
                                    }
                                    Button(
                                        onClick = {
                                            storageMachine?.send(
                                                ConversationStorageMachine.Event
                                                    .UseManagedRequested
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Use managed storage instead")
                                    }
                                }
                                is ConversationStorageMachine.State.ConfirmingManagedReset -> {
                                    Text(
                                        text = "This switches to managed storage without " +
                                            "importing the working folder's conversations. " +
                                            "The folder itself is not deleted.",
                                        style = MaterialTheme.typography.bodySmall
                                    )
                                    Button(
                                        onClick = {
                                            storageMachine?.send(
                                                ConversationStorageMachine.Event
                                                    .ManagedResetConfirmed
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Switch without importing")
                                    }
                                    TextButton(
                                        onClick = {
                                            storageMachine?.send(
                                                ConversationStorageMachine.Event
                                                    .ManagedResetCancelled
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Cancel")
                                    }
                                }
                                is ConversationStorageMachine.State.RequestingPermission -> {
                                    CircularProgressIndicator()
                                    Text("Requesting folder access…")
                                }
                            }
                            if (storageState != null &&
                                storageMachine?.errorMessage != null
                            ) {
                                Text(
                                    text = storageMachine.errorMessage ?: "",
                                    color = MaterialTheme.colorScheme.error,
                                    style = MaterialTheme.typography.bodyMedium
                                )
                            }
                            Text(
                                text = "Move conversations to another device",
                                style = MaterialTheme.typography.titleMedium
                            )
                            Text(
                                text = "Export a versioned handoff file, then import it on " +
                                    "the other device. This does not continuously sync " +
                                    "devices.",
                                style = MaterialTheme.typography.bodyMedium
                            )
                            Button(
                                onClick = {
                                    handoffMachine?.send(
                                        ConversationHandoffMachine.Event.ExportRequested
                                    )
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Export conversations")
                            }
                            if (handoffState?.exported != null) {
                                Button(
                                    onClick = onExportHandoff,
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Text("Save handoff file")
                                }
                            }
                            Button(
                                onClick = onImportHandoff,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Import handoff file")
                            }
                            if (handoffState?.state is ConversationHandoffMachine.State.Imported) {
                                Text(
                                    text = "Imported " +
                                        (handoffState.importedConversationCount) +
                                        " conversations.",
                                    color = MaterialTheme.colorScheme.primary,
                                    style = MaterialTheme.typography.bodyMedium
                                )
                            }
                            if (handoffState?.errorMessage != null) {
                                Text(
                                    text = handoffState.errorMessage,
                                    color = MaterialTheme.colorScheme.error,
                                    style = MaterialTheme.typography.bodyMedium
                                )
                            }
                        }
                    }
                    SettingsSection.Devices -> {
                        SettingsSection(title = "Devices and session") {
                            TextButton(onClick = onLinkDevice) {
                                Text("Link a device")
                            }
                            TextButton(onClick = onSignOut, enabled = !isSigningOut && !isDeleting) {
                                Text(if (isSigningOut) "Signing out…" else "Sign out")
                            }
                            if (signOutError != null) {
                                Text(signOutError, color = MaterialTheme.colorScheme.error)
                            }
                        }
                    }
                    SettingsSection.Support -> {
                        SettingsSection(title = "Support and legal") {
                            Text(
                                text = "Privacy and legal",
                                style = MaterialTheme.typography.titleMedium
                            )
                            TextButton(
                                onClick = {
                                    uriHandler.openUri("https://agentp.lease/privacy")
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Privacy policy")
                            }
                            TextButton(
                                onClick = {
                                    uriHandler.openUri("https://agentp.lease/terms")
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Terms of service")
                            }
                            TextButton(
                                onClick = {
                                    uriHandler.openUri(
                                        "https://agentp.lease/account-deletion"
                                    )
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Account deletion instructions")
                            }
                            TextButton(
                                onClick = {
                                    uriHandler.openUri("https://agentp.lease/support")
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("Support")
                            }
                        }
                    }
                    SettingsSection.Danger -> {
                        if (state !is AccountSettingsMachine.State.Deleted) {
                            SettingsSection(title = "Danger zone") {
                                Text(
                                    text = "Delete account",
                                    style = MaterialTheme.typography.titleMedium
                                )
                                Text(
                                    text = "Permanently delete your passkey account, " +
                                        "sessions, device links, and server-side data. " +
                                        "This cannot be undone.",
                                    style = MaterialTheme.typography.bodyMedium
                                )
                                if (state is AccountSettingsMachine.State.ConfirmingDeletion) {
                                    Text(
                                        text = "Are you sure?",
                                        style = MaterialTheme.typography.titleSmall
                                    )
                                    Button(
                                        onClick = {
                                            onEvent(
                                                AccountSettingsMachine.Event.DeleteConfirmed
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Yes, delete my account")
                                    }
                                    TextButton(
                                        onClick = {
                                            onEvent(
                                                AccountSettingsMachine.Event.DeleteCancelled
                                            )
                                        },
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        Text("Cancel")
                                    }
                                } else {
                                    Button(
                                        onClick = {
                                            onEvent(
                                                AccountSettingsMachine.Event.DeleteRequested
                                            )
                                        },
                                        enabled = !isSaving && !isDeleting,
                                        modifier = Modifier.fillMaxWidth()
                                    ) {
                                        if (isDeleting) {
                                            CircularProgressIndicator(
                                                modifier = Modifier.width(20.dp)
                                            )
                                            Spacer(modifier = Modifier.width(8.dp))
                                            Text("Deleting…")
                                        } else {
                                            Text("Delete account")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private enum class SettingsSection(val title: String) {
    Account("Account"),
    Conversations("Conversations and files"),
    Devices("Devices and session"),
    Support("Support and legal"),
    Danger("Danger zone")
}

@Composable
private fun SettingsSection(
    title: String,
    content: @Composable () -> Unit
) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleLarge
            )
            content()
        }
    }
}

private val previewUser = PasskeyUser(
    id = "preview-user",
    name = "user-preview-user",
    displayName = "Agent Please user"
)

@Preview(showBackground = true)
@Composable
private fun AccountSettingsScreenEditingPreview() {
    AgentPleaseTheme {
        AccountSettingsScreen(
            state = AccountSettingsMachine.State.Editing(
                previewUser,
                null
            ),
            onEvent = {},
            onBack = {}
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun AccountSettingsScreenSavedPreview() {
    AgentPleaseTheme {
        AccountSettingsScreen(
            state = AccountSettingsMachine.State.Saved(previewUser),
            onEvent = {},
            onBack = {}
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun AccountSettingsScreenFailedPreview() {
    AgentPleaseTheme {
        AccountSettingsScreen(
            state = AccountSettingsMachine.State.Editing(
                previewUser,
                "The account could not be updated."
            ),
            onEvent = {},
            onBack = {}
        )
    }
}