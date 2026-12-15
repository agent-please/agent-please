package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme

@Composable
fun FeedbackSheet(
    machine: FeedbackMachine,
    modifier: Modifier = Modifier
) {
    val state = machine.state
    if (state is FeedbackMachine.State.Closed) return

    if (state is FeedbackMachine.State.Submitted) {
        val uriHandler = LocalUriHandler.current
        AlertDialog(
            modifier = modifier,
            onDismissRequest = {
                machine.send(FeedbackMachine.Event.Dismissed)
            },
            title = { Text("Feedback submitted") },
            text = {
                Column {
                    Text(
                        "Thanks — Agent P sent your feedback to the team."
                    )
                    Text(
                        state.kind.label,
                        style = MaterialTheme.typography.labelLarge
                    )
                    Text("Support reference: ${state.supportId}")
                    TextButton(
                        onClick = {
                            uriHandler.openUri(state.issueUrl)
                        }
                    ) {
                        Text("View issue #${state.issueNumber}")
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        machine.send(FeedbackMachine.Event.Dismissed)
                    }
                ) {
                    Text("Done")
                }
            }
        )
        return
    }

    AlertDialog(
        modifier = modifier,
        onDismissRequest = {
            machine.send(FeedbackMachine.Event.CancelRequested)
        },
        title = { Text("Send feedback") },
        text = {
            Column {
                Text(
                    "Review the details Agent P collected, then send them to the team. Your feedback will be posted as a public GitHub issue, so do not include sensitive information.",
                    style = MaterialTheme.typography.bodySmall
                )
                var kindExpanded by remember { mutableStateOf(false) }
                Text(
                    "Type",
                    style = MaterialTheme.typography.labelMedium
                )
                Box(modifier = Modifier.fillMaxWidth()) {
                    OutlinedButton(
                        onClick = { kindExpanded = true },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(
                            machine.kind.label,
                            modifier = Modifier.weight(1f)
                        )
                        Text("▾")
                    }
                    DropdownMenu(
                        expanded = kindExpanded,
                        onDismissRequest = { kindExpanded = false }
                    ) {
                        FeedbackKind.entries.forEach { kind ->
                            DropdownMenuItem(
                                text = { Text(kind.label) },
                                onClick = {
                                    machine.send(
                                        FeedbackMachine.Event
                                            .KindChanged(kind)
                                    )
                                    kindExpanded = false
                                }
                            )
                        }
                    }
                }
                OutlinedTextField(
                    value = machine.title,
                    onValueChange = {
                        machine.send(
                            FeedbackMachine.Event.TitleChanged(it)
                        )
                    },
                    label = { Text("Title") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                OutlinedTextField(
                    value = machine.description,
                    onValueChange = {
                        machine.send(
                            FeedbackMachine.Event
                                .DescriptionChanged(it)
                        )
                    },
                    label = { Text("Description") },
                    minLines = 4,
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 120.dp)
                )
                if (state is FeedbackMachine.State.Failed) {
                    Text(
                        state.message,
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = state !is FeedbackMachine.State.Submitting,
                onClick = {
                    machine.send(
                        FeedbackMachine.Event.SubmitRequested
                    )
                }
            ) {
                Text(
                    if (state is FeedbackMachine.State.Submitting) {
                        "Submitting…"
                    } else {
                        "Send feedback"
                    }
                )
            }
        },
        dismissButton = {
            TextButton(
                onClick = {
                    machine.send(
                        FeedbackMachine.Event.CancelRequested
                    )
                }
            ) {
                Text("Cancel")
            }
        }
    )
}

@Preview(showBackground = true)
@Composable
private fun FeedbackSheetPreview() {
    AgentPleaseTheme {
        FeedbackSheet(
            machine = FeedbackMachine(
                userId = "preview-user",
                scope = kotlinx.coroutines.CoroutineScope(
                    kotlinx.coroutines.Dispatchers.Main
                ),
                transportActors = com.atmzaiinformationtechnologyltd
                    .agentplease.shared.transport.TransportActors(
                        send = { error("Not available in previews") }
                    ),
                appVersion = "9"
            ).also {
                it.send(
                    FeedbackMachine.Event.Opened(
                        kind = FeedbackKind.Bug,
                        title = "Camera preview is sideways",
                        description = "Switching cameras rotates the preview."
                    )
                )
            }
        )
    }
}