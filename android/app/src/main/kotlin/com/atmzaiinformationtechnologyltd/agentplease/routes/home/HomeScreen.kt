package com.atmzaiinformationtechnologyltd.agentplease.routes.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atmzaiinformationtechnologyltd.agentplease.components.atoms.AgentPFace
import com.atmzaiinformationtechnologyltd.agentplease.components.atoms.CompactActionButton
import com.atmzaiinformationtechnologyltd.agentplease.components.atoms.CompactActionButtonStyle
import com.atmzaiinformationtechnologyltd.agentplease.routes.billing.BillingMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationHistoryMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationRecord
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.liveConversationHistoryActors
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.PasskeyUser

@Composable
fun HomeScreen(
    state: HomeMachine.State,
    onEvent: (HomeMachine.Event) -> Unit,
    onLinkDevice: (String) -> Unit,
    onStartLiveConversation: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
    onOpenHistory: (String) -> Unit = {},
    onOpenConversation: (String, ConversationRecord) -> Unit = { _, _ -> },
    billingState: BillingMachine.State? = null,
    onOpenBilling: () -> Unit = {}
) {
    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = MaterialTheme.colorScheme.background,
        contentWindowInsets = WindowInsets.safeDrawing.only(
            WindowInsetsSides.Top + WindowInsetsSides.Horizontal
        ),
        topBar = {
            if (billingState != null) {
                Row(
                    modifier = Modifier.fillMaxWidth()
                        .windowInsetsPadding(
                            WindowInsets.safeDrawing.only(
                                WindowInsetsSides.Top + WindowInsetsSides.Horizontal
                            )
                        )
                        .padding(horizontal = 12.dp),
                    horizontalArrangement = Arrangement.End
                ) {
                        val credits =
                            when (val current = billingState) {
                                is BillingMachine.State.Ready ->
                                    current.wallet.availableCredits
                                        .toString()
                                is BillingMachine.State.Purchasing ->
                                    current.wallet.availableCredits
                                        .toString()
                                is BillingMachine.State.Restoring ->
                                    current.wallet.availableCredits
                                        .toString()
                                is BillingMachine.State.Pending ->
                                    current.wallet.availableCredits
                                        .toString()
                                is BillingMachine.State.Failed ->
                                    current.wallet?.availableCredits
                                        ?.toString() ?: "—"
                                BillingMachine.State.Idle,
                                BillingMachine.State.Loading -> "—"
                            }
                        TextButton(onClick = onOpenBilling) {
                            Text("Credits: $credits")
                        }
                }
            }
        },
        bottomBar = {
            val actionUserId =
                when (val current = state) {
                    is HomeMachine.State.SignedIn -> current.user.id
                    is HomeMachine.State.Failed -> current.user.id
                    else -> null
                }
            if (actionUserId != null) {
                Row(
                    modifier = Modifier.fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement =
                        Arrangement.spacedBy(8.dp, Alignment.End)
                ) {
                    CompactActionButton(
                        text = "Talk",
                        icon = Icons.Filled.Mic,
                        accessibilityLabel = "Start live conversation",
                        style = CompactActionButtonStyle.Primary,
                        onClick = onStartLiveConversation
                    )
                    CompactActionButton(
                        text = "Link",
                        icon = Icons.Filled.Link,
                        accessibilityLabel = "Link a device",
                        onClick = { onLinkDevice(actionUserId) }
                    )
                    CompactActionButton(
                        text = "Settings",
                        icon = Icons.Filled.Settings,
                        accessibilityLabel = "Account settings",
                        onClick = onOpenSettings
                    )
                }
            }
        }
    ) { contentPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(contentPadding)
                .padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Column(
                modifier = Modifier.widthIn(max = 480.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                AgentPFace(
                    isSpeaking = false,
                    size = 72.dp
                )
                when (state) {
                    is HomeMachine.State.SignedIn ->
                        HomeContent(
                            user = state.user,
                            onEvent = onEvent,
                            onLinkDevice = onLinkDevice,
                            onStartLiveConversation =
                                onStartLiveConversation,
                            onOpenSettings = onOpenSettings,
                            onOpenHistory = onOpenHistory,
                            onOpenConversation =
                                onOpenConversation
                        )
                    is HomeMachine.State.SigningOut ->
                        CircularProgressIndicator()
                    is HomeMachine.State.Failed ->
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            HomeContent(
                                user = state.user,
                                onEvent = onEvent,
                                onLinkDevice = onLinkDevice,
                                onStartLiveConversation =
                                    onStartLiveConversation,
                                onOpenSettings = onOpenSettings,
                                onOpenHistory = onOpenHistory,
                                onOpenConversation =
                                    onOpenConversation
                            )
                            Text(
                                text = state.message,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                color = MaterialTheme.colorScheme.error,
                                textAlign = TextAlign.Center
                            )
                        }
                    HomeMachine.State.SignedOut ->
                        CircularProgressIndicator()
                }
            }
        }
    }
}

@Composable
private fun HomeContent(
    user: PasskeyUser,
    onEvent: (HomeMachine.Event) -> Unit,
    onLinkDevice: (String) -> Unit,
    onStartLiveConversation: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenHistory: (String) -> Unit,
    onOpenConversation: (String, ConversationRecord) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val historyMachine = remember(user.id, scope) {
        ConversationHistoryMachine(
            userId = user.id,
            actors = liveConversationHistoryActors(
                context = context,
                userId = user.id
            ),
            scope = scope
        )
    }
    val historyState by historyMachine.state
        .collectAsStateWithLifecycle()

    LaunchedEffect(historyMachine) {
        historyMachine.send(
            ConversationHistoryMachine.Event.Appeared
        )
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = "Welcome, ${user.displayName}",
            modifier = Modifier.fillMaxWidth(),
            style = MaterialTheme.typography.headlineSmall,
            color = MaterialTheme.colorScheme.onBackground,
            textAlign = TextAlign.Center
        )
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.Start,
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = "Recent conversations",
                    modifier = Modifier.weight(1f),
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onBackground
                )
                TextButton(onClick = { onOpenHistory(user.id) }) {
                    Text("See all")
                }
            }
            when (val state = historyState) {
                ConversationHistoryMachine.State.Loading ->
                    CircularProgressIndicator()
                is ConversationHistoryMachine.State.Failed ->
                    Text(
                        text = state.message,
                        color =
                            MaterialTheme.colorScheme.error,
                        style =
                            MaterialTheme.typography.bodySmall
                    )
                is ConversationHistoryMachine.State.Ready ->
                    if (state.conversations.isEmpty()) {
                        Text(
                            text =
                                "Your saved conversations will " +
                                    "appear here.",
                            color = MaterialTheme
                                .colorScheme
                                .onSurfaceVariant,
                            style =
                                MaterialTheme.typography.bodySmall
                        )
                    } else {
                        for (conversation in
                            state.conversations.take(3)
                        ) {
                            TextButton(
                                onClick = {
                                    onOpenConversation(
                                        user.id,
                                        conversation
                                    )
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text(
                                    text = conversation.title,
                                    modifier =
                                        Modifier.fillMaxWidth(),
                                    color = MaterialTheme
                                        .colorScheme
                                        .onBackground
                                )
                            }
                        }
                    }
            }
        }
        TextButton(onClick = { onEvent(HomeMachine.Event.SignOutRequested) }) {
            Text("Sign out")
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
private fun HomeScreenSignedInPreview() {
    AgentPleaseTheme {
        HomeScreen(
            state = HomeMachine.State.SignedIn(previewUser),
            onEvent = {},
            onLinkDevice = {},
            onStartLiveConversation = {},
            onOpenSettings = {}
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun HomeScreenFailedPreview() {
    AgentPleaseTheme {
        HomeScreen(
            state = HomeMachine.State.Failed(
                previewUser,
                "The session could not be ended."
            ),
            onEvent = {},
            onLinkDevice = {},
            onStartLiveConversation = {},
            onOpenSettings = {}
        )
    }
}