package com.atmzaiinformationtechnologyltd.agentplease.routes.devices

import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesRoute(
    userId: String,
    actors: DeviceSignalingActors,
    onConnect: (DaemonDevice) -> Unit
) {
    val scope = rememberCoroutineScope()
    val controllerId = remember { java.util.UUID.randomUUID().toString() }
    val controllerName = remember { Build.MODEL ?: "Android" }
    val machine = remember(userId, controllerId, actors, scope) {
        DevicesMachine(
            controllerId = controllerId,
            controllerName = controllerName,
            actors = actors,
            scope = scope
        )
    }
    val state by machine.state.collectAsStateWithLifecycle()
    LaunchedEffect(machine, userId) {
        machine.send(DevicesMachine.Event.StartRequested(userId))
    }
    DisposableEffect(machine) {
        onDispose { machine.send(DevicesMachine.Event.StopRequested) }
    }
    DevicesContent(
        state = state,
        onRetry = { machine.send(DevicesMachine.Event.StartRequested(userId)) },
        onConnect = onConnect
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesContent(
    state: DevicesMachine.State,
    onRetry: () -> Unit,
    onConnect: (DaemonDevice) -> Unit
) {
    Scaffold(
        topBar = {
            TopAppBar(title = { Text("Devices") })
        }
    ) { contentPadding ->
        when (state) {
            DevicesMachine.State.Idle,
            is DevicesMachine.State.Connecting -> {
                Row(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(contentPadding)
                        .padding(24.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    CircularProgressIndicator()
                    Text("Looking for your devices…")
                }
            }

            is DevicesMachine.State.Failed -> {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(contentPadding)
                        .padding(24.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(
                        text = state.message,
                        color = MaterialTheme.colorScheme.error
                    )
                    Button(onClick = onRetry) {
                        Text("Try Again")
                    }
                }
            }

            is DevicesMachine.State.Connected -> {
                if (state.devices.isEmpty()) {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(contentPadding)
                            .padding(24.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = "No connected devices",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = "Install Agent Please Daemon on a Mac, Windows, or Linux computer and sign in to the same account.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                } else {
                    LazyColumn(
                        modifier = Modifier.padding(contentPadding),
                        contentPadding = PaddingValues(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        item {
                            Text(
                                text = "Connected devices",
                                style = MaterialTheme.typography.titleSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        items(
                            items = state.devices,
                            key = { it.id }
                        ) { device ->
                            Card(modifier = Modifier.fillMaxWidth()) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(16.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    Icon(
                                        Icons.Filled.Computer,
                                        contentDescription = null
                                    )
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = device.name,
                                            style = MaterialTheme.typography.titleMedium
                                        )
                                        Text(
                                            text = if (
                                                device.hostname != null &&
                                                device.hostname != device.name
                                            ) {
                                                "${device.hostname} · Online · Agent Please Daemon"
                                            } else {
                                                "Online · Agent Please Daemon"
                                            },
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                    Button(onClick = { onConnect(device) }) {
                                        Text("Connect")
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteDeviceRoute(
    userId: String,
    deviceId: String,
    deviceName: String,
    hostname: String,
    actors: DeviceSignalingActors,
    onBack: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val controllerId = remember { java.util.UUID.randomUUID().toString() }
    val controllerName = remember { Build.MODEL ?: "Android" }
    val device = remember(deviceId, deviceName, hostname) {
        DaemonDevice(
            id = deviceId,
            role = DaemonDeviceRole.Desktop,
            name = deviceName,
            hostname = hostname.ifEmpty { null }
        )
    }
    val machine = remember(deviceId, userId, controllerId, actors, scope) {
        RemoteDeviceMachine(
            device = device,
            userId = userId,
            controllerId = controllerId,
            controllerName = controllerName,
            actors = actors,
            scope = scope
        )
    }
    val state by machine.state.collectAsStateWithLifecycle()
    var goal by remember { mutableStateOf("") }
    var isUpdateConfirmationPresented by remember { mutableStateOf(false) }
    LaunchedEffect(machine) {
        machine.send(RemoteDeviceMachine.Event.StartRequested)
    }
    DisposableEffect(machine) {
        onDispose {
            machine.send(RemoteDeviceMachine.Event.DisconnectRequested)
        }
    }
    RemoteDeviceContent(
        state = state,
        goal = goal,
        onGoalChange = { goal = it },
        onRetry = { machine.send(RemoteDeviceMachine.Event.RetryRequested) },
        onTaskSelected = {
            machine.send(RemoteDeviceMachine.Event.TaskSelected(it))
        },
        onRunTask = {
            machine.send(RemoteDeviceMachine.Event.TaskStartRequested(goal))
            goal = ""
        },
        onStopTask = {
            machine.send(RemoteDeviceMachine.Event.TaskStopRequested)
        },
        onUpdateRequested = { isUpdateConfirmationPresented = true },
        onUpdateDismissed = {
            machine.send(RemoteDeviceMachine.Event.UpdateDismissed)
        },
        onConversationSelected = {
            machine.send(RemoteDeviceMachine.Event.ConversationSelected(it))
        },
        onNewConversation = {
            machine.send(RemoteDeviceMachine.Event.NewConversationRequested)
        },
        onComposerChange = {
            machine.send(RemoteDeviceMachine.Event.ComposerChanged(it))
        },
        onSendConversation = {
            machine.send(RemoteDeviceMachine.Event.ConversationSendRequested)
        },
        onStopConversation = {
            machine.send(RemoteDeviceMachine.Event.ConversationStopRequested)
        },
        onBack = onBack
    )
    if (isUpdateConfirmationPresented) {
        AlertDialog(
            onDismissRequest = { isUpdateConfirmationPresented = false },
            title = { Text("Install daemon update?") },
            text = {
                Text(
                    "This stops any active task on this device and restarts the daemon after installing."
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        isUpdateConfirmationPresented = false
                        machine.send(
                            RemoteDeviceMachine.Event.UpdateInstallRequested
                        )
                    }
                ) {
                    Text("Update Now")
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { isUpdateConfirmationPresented = false }
                ) {
                    Text("Cancel")
                }
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteDeviceContent(
    state: RemoteDeviceMachine.State,
    goal: String,
    onGoalChange: (String) -> Unit,
    onRetry: () -> Unit,
    onTaskSelected: (String) -> Unit,
    onRunTask: () -> Unit,
    onStopTask: () -> Unit,
    onUpdateRequested: () -> Unit = {},
    onUpdateDismissed: () -> Unit = {},
    onConversationSelected: (String) -> Unit = {},
    onNewConversation: () -> Unit = {},
    onComposerChange: (String) -> Unit = {},
    onSendConversation: () -> Unit = {},
    onStopConversation: () -> Unit = {},
    onBack: () -> Unit
) {
    val selectedSnapshot = state.selectedTaskId?.let(state.snapshots::get)
    val selectedConversation = state.selectedConversationId?.let(
        state.conversations::get
    )
    val conversationMessages = state.selectedConversationId?.let {
        state.conversationMessages[it]
    } ?: emptyList()
    val activeConversationTask = state.selectedConversationId?.let { id ->
        (state.conversationTasks[id] ?: emptyList())
            .mapNotNull(state.snapshots::get)
            .firstOrNull { !it.state.isTerminal }
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(state.device.name) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(
                            Icons.AutoMirrored.Filled.ArrowBack,
                            contentDescription = "Back"
                        )
                    }
                }
            )
        }
    ) { contentPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(contentPadding),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item {
                Card(modifier = Modifier.fillMaxWidth()) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = "Connection",
                            style = MaterialTheme.typography.titleMedium
                        )
                        when (val phase = state.phase) {
                            RemoteDeviceMachine.Phase.Connecting -> {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    CircularProgressIndicator()
                                    Text("Connecting to ${state.device.name}…")
                                }
                            }

                            RemoteDeviceMachine.Phase.Connected -> {
                                Text(
                                    text = "Connected",
                                    color = MaterialTheme.colorScheme.primary
                                )
                            }

                            is RemoteDeviceMachine.Phase.Failed -> {
                                Text(
                                    text = phase.message,
                                    color = MaterialTheme.colorScheme.error
                                )
                                Button(onClick = onRetry) {
                                    Text("Try Again")
                                }
                            }

                            RemoteDeviceMachine.Phase.Disconnected -> {
                                Text(
                                    text = "Disconnected",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                        state.errorMessage?.let { message ->
                            Text(
                                text = message,
                                color = MaterialTheme.colorScheme.error
                            )
                        }
                        state.device.hostname
                            ?.takeIf { it != state.device.name }
                            ?.let { hostname ->
                                Text(
                                    text = "Hostname: $hostname",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                    }
                }
            }

            state.availableUpdate?.let { update ->
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                text = "Update available",
                                style = MaterialTheme.typography.titleMedium
                            )
                            Text(
                                text = "Version ${update.version}",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = "Installing stops any active task, downloads and verifies the release, then restarts the daemon.",
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            when (state.updateStatus) {
                                DaemonUpdateStatus.Idle,
                                DaemonUpdateStatus.Failed -> {
                                    state.updateError?.let { error ->
                                        Text(
                                            text = error,
                                            color = MaterialTheme.colorScheme.error
                                        )
                                    }
                                    Row(
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Button(onClick = onUpdateRequested) {
                                            Text("Update Now")
                                        }
                                        OutlinedButton(onClick = onUpdateDismissed) {
                                            Text("Later")
                                        }
                                    }
                                }

                                DaemonUpdateStatus.Installing -> {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                                    ) {
                                        CircularProgressIndicator()
                                        Text("Installing…")
                                    }
                                }

                                DaemonUpdateStatus.Installed -> {
                                    Text(
                                        text = "Update installed. Reconnecting…",
                                        color = MaterialTheme.colorScheme.primary
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (state.conversationsLoaded) {
                item {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "Conversations",
                            style = MaterialTheme.typography.titleMedium
                        )
                        OutlinedButton(onClick = onNewConversation) {
                            Text("New")
                        }
                    }
                }
                if (state.conversationOrder.isEmpty()) {
                    item {
                        Text(
                            text = "No conversations on this device yet.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                items(
                    items = state.conversationOrder,
                    key = { it }
                ) { conversationId ->
                    val conversation = state.conversations[conversationId]
                    if (conversation != null) {
                        OutlinedButton(
                            onClick = { onConversationSelected(conversationId) },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                text = conversation.title,
                                modifier = Modifier.weight(1f),
                                maxLines = 1
                            )
                            Text(
                                text = buildString {
                                    append(conversation.messageCount)
                                    append(
                                        if (conversation.messageCount == 1) {
                                            " message"
                                        } else {
                                            " messages"
                                        }
                                    )
                                    if (conversation.activeTaskId != null) {
                                        append(" · Running")
                                    }
                                },
                                style = MaterialTheme.typography.bodySmall
                            )
                        }
                    }
                }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            if (selectedConversation != null) {
                                Text(
                                    text = selectedConversation.title,
                                    style = MaterialTheme.typography.titleMedium
                                )
                            } else {
                                Text(
                                    text = "Start a conversation",
                                    style = MaterialTheme.typography.titleMedium
                                )
                                Text(
                                    text = "Ask this device to do something, then keep following up in the same conversation. The transcript is stored on the device and can be resumed after reconnecting.",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            conversationMessages.forEach { message ->
                                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text(
                                        text = when (message.role) {
                                            ConversationMessageRole.User -> "You"
                                            ConversationMessageRole.Assistant -> "Agent P"
                                            ConversationMessageRole.Tool -> "Tool"
                                            ConversationMessageRole.System -> "System"
                                        },
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                    Text(text = message.text)
                                }
                            }
                            if (conversationMessages.isEmpty() &&
                                selectedConversation != null
                            ) {
                                Text(
                                    text = "No messages yet.",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            OutlinedTextField(
                                value = state.composer,
                                onValueChange = onComposerChange,
                                modifier = Modifier.fillMaxWidth(),
                                minLines = 2,
                                maxLines = 5,
                                label = { Text("Message this device…") }
                            )
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Button(
                                    onClick = onSendConversation,
                                    enabled = state.phase ==
                                        RemoteDeviceMachine.Phase.Connected &&
                                        state.composer.trim().isNotEmpty()
                                ) {
                                    Text(
                                        if (selectedConversation == null) {
                                            "Start conversation"
                                        } else {
                                            "Send"
                                        }
                                    )
                                }
                                if (activeConversationTask != null) {
                                    OutlinedButton(
                                        onClick = onStopConversation
                                    ) {
                                        Text("Stop task")
                                    }
                                }
                            }
                        }
                    }
                }
            } else if (selectedSnapshot != null) {
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                text = "Current task",
                                style = MaterialTheme.typography.titleMedium
                            )
                            Text(
                                text = selectedSnapshot.goal,
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = selectedSnapshot.state.name
                                    .lowercase()
                                    .replaceFirstChar { it.uppercase() },
                                color = when (selectedSnapshot.state) {
                                    DaemonTaskState.Succeeded ->
                                        MaterialTheme.colorScheme.primary

                                    DaemonTaskState.Failed,
                                    DaemonTaskState.Stopped ->
                                        MaterialTheme.colorScheme.error

                                    else -> MaterialTheme.colorScheme.tertiary
                                }
                            )
                            selectedSnapshot.provider?.let { provider ->
                                Text(
                                    text = provider,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            Text(
                                text = "${selectedSnapshot.toolCount} tools · step ${selectedSnapshot.stepCount}",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            selectedSnapshot.message?.takeIf { it.isNotEmpty() }?.let {
                                Text(text = it)
                            }
                        }
                    }
                }
            } else if (state.selectedTaskId != null) {
                item {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        CircularProgressIndicator()
                        Text("Starting task…")
                    }
                }
            }

            if (state.taskOrder.size > 1) {
                item {
                    Text(
                        text = "Tasks",
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                items(
                    items = state.taskOrder,
                    key = { it }
                ) { taskId ->
                    val snapshot = state.snapshots[taskId]
                    if (snapshot != null) {
                        OutlinedButton(
                            onClick = { onTaskSelected(taskId) },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                text = snapshot.goal,
                                modifier = Modifier.weight(1f),
                                maxLines = 1
                            )
                            if (taskId == state.selectedTaskId) {
                                Text("Selected")
                            }
                        }
                    }
                }
            }

            item {
                Text(
                    text = "Activity",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            if (state.activities.isEmpty()) {
                item {
                    Text(
                        text = "No activity yet.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            } else {
                items(
                    items = state.activities,
                    key = { it.id }
                ) { activity ->
                    Text(
                        text = activity.text,
                        color = if (activity.isError) {
                            MaterialTheme.colorScheme.error
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        }
                    )
                }
            }

            if (!state.conversationsLoaded) {
                item {
                    Text(
                        text = "New task",
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                item {
                    OutlinedTextField(
                        value = goal,
                        onValueChange = onGoalChange,
                        modifier = Modifier.fillMaxWidth(),
                        minLines = 2,
                        maxLines = 5,
                        label = { Text("What should this device do?") }
                    )
                }
                item {
                    Button(
                        onClick = onRunTask,
                        enabled = state.phase ==
                            RemoteDeviceMachine.Phase.Connected &&
                            goal.trim().isNotEmpty()
                    ) {
                        Text("Run task")
                    }
                }
            }

            if (!state.conversationsLoaded &&
                selectedSnapshot != null &&
                !selectedSnapshot.state.isTerminal
            ) {
                item {
                    OutlinedButton(onClick = onStopTask) {
                        Text("Stop task")
                    }
                }
            }
        }
    }
}

@Preview(showBackground = true)
@Composable
private fun DevicesPreview() {
    AgentPleaseTheme {
        DevicesContent(
            state = DevicesMachine.State.Connected(
                userId = "preview-user",
                devices = listOf(
                    DaemonDevice(
                        id = "mac-1",
                        role = DaemonDeviceRole.Desktop,
                        name = "Studio Mac"
                    )
                )
            ),
            onRetry = {},
            onConnect = {}
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun RemoteDevicePreview() {
    val taskId = "task-1"
    AgentPleaseTheme {
        RemoteDeviceContent(
            state = RemoteDeviceMachine.State(
                device = DaemonDevice(
                    id = "mac-1",
                    role = DaemonDeviceRole.Desktop,
                    name = "Studio Mac"
                ),
                phase = RemoteDeviceMachine.Phase.Connected,
                snapshots = mapOf(
                    taskId to DaemonTaskSnapshot(
                        taskId = taskId,
                        goal = "Check the deployment",
                        state = DaemonTaskState.Running,
                        provider = "amazon-ergo",
                        stepCount = 2,
                        toolCount = 6
                    )
                ),
                taskOrder = listOf(taskId),
                selectedTaskId = taskId
            ),
            goal = "",
            onGoalChange = {},
            onRetry = {},
            onTaskSelected = {},
            onRunTask = {},
            onStopTask = {},
            onUpdateRequested = {},
            onUpdateDismissed = {},
            onBack = {}
        )
    }
}