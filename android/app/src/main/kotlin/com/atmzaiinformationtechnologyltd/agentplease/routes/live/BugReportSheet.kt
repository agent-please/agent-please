package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme

@Composable
fun BugReportSheet(
    machine: BugReportMachine,
    modifier: Modifier = Modifier
) {
    val state = machine.state
    if (state is BugReportMachine.State.Closed) return

    if (state is BugReportMachine.State.Submitted) {
        val uriHandler = LocalUriHandler.current
        AlertDialog(
            modifier = modifier,
            onDismissRequest = {
                machine.send(BugReportMachine.Event.Dismissed)
            },
            title = { Text("Bug report submitted") },
            text = {
                Column {
                    Text(
                        "Thanks — Agent P sent the report to the team."
                    )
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
                        machine.send(BugReportMachine.Event.Dismissed)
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
            machine.send(BugReportMachine.Event.CancelRequested)
        },
        title = { Text("Report a bug") },
        text = {
            Column {
                Text(
                    "Review the details Agent P collected, then send them to the team. The report will be posted as a public GitHub issue, so do not include sensitive information.",
                    style = MaterialTheme.typography.bodySmall
                )
                OutlinedTextField(
                    value = machine.title,
                    onValueChange = {
                        machine.send(
                            BugReportMachine.Event.TitleChanged(it)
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
                            BugReportMachine.Event
                                .DescriptionChanged(it)
                        )
                    },
                    label = { Text("What happened?") },
                    minLines = 4,
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 120.dp)
                )
                if (state is BugReportMachine.State.Failed) {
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
                enabled = state !is BugReportMachine.State.Submitting,
                onClick = {
                    machine.send(
                        BugReportMachine.Event.SubmitRequested
                    )
                }
            ) {
                Text(
                    if (state is BugReportMachine.State.Submitting) {
                        "Submitting…"
                    } else {
                        "Submit report"
                    }
                )
            }
        },
        dismissButton = {
            TextButton(
                onClick = {
                    machine.send(
                        BugReportMachine.Event.CancelRequested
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
private fun BugReportSheetPreview() {
    AgentPleaseTheme {
        BugReportSheet(
            machine = BugReportMachine(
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
                    BugReportMachine.Event.Opened(
                        title = "Camera preview is sideways",
                        description = "Switching cameras rotates the preview."
                    )
                )
            }
        )
    }
}