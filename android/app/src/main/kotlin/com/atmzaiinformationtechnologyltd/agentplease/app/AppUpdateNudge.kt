package com.atmzaiinformationtechnologyltd.agentplease.app

import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.tooling.preview.Preview
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.emptyFlow

@Composable
fun AppUpdateNudge(
    machine: AppUpdateMachine,
    snackbarHostState: SnackbarHostState
) {
    val state by machine.state.collectAsStateWithLifecycle()
    LaunchedEffect(machine, snackbarHostState, state) {
        snackbarHostState.currentSnackbarData?.dismiss()
        when (val current = state) {
            is AppUpdateMachine.State.Available -> {
                val result = snackbarHostState.showSnackbar(
                    message =
                        "Update available: version ${current.availableVersionCode}",
                    actionLabel = "Update",
                    withDismissAction = true,
                    duration = SnackbarDuration.Indefinite
                )
                machine.send(
                    if (result == SnackbarResult.ActionPerformed) {
                        AppUpdateMachine.Event.UpdateRequested
                    } else {
                        AppUpdateMachine.Event.Dismissed
                    }
                )
            }
            AppUpdateMachine.State.Downloaded -> {
                val result = snackbarHostState.showSnackbar(
                    message = "Update downloaded",
                    actionLabel = "Restart",
                    withDismissAction = true,
                    duration = SnackbarDuration.Indefinite
                )
                machine.send(
                    if (result == SnackbarResult.ActionPerformed) {
                        AppUpdateMachine.Event.RestartRequested
                    } else {
                        AppUpdateMachine.Event.Dismissed
                    }
                )
            }
            else -> Unit
        }
    }
}

@Preview
@Composable
private fun AppUpdateNudgePreview() {
    val snackbarHostState = remember { SnackbarHostState() }
    AppUpdateNudge(
        machine = AppUpdateMachine(
            actors = AppUpdateMachine.Actors(
                checkForUpdate = {
                    AppUpdateMachine.StoreUpdate(
                        isUpdateAvailable = true,
                        availableVersionCode = 7,
                        isFlexibleUpdateAllowed = true,
                        installStatus =
                            AppUpdateMachine.StoreInstallStatus.UNKNOWN
                    )
                },
                startFlexibleUpdate = { false },
                observeInstallStatus = { emptyFlow() },
                completeUpdate = {}
            ),
            scope = CoroutineScope(Dispatchers.Main),
            initialState = AppUpdateMachine.State.Available(7)
        ),
        snackbarHostState = snackbarHostState
    )
    SnackbarHost(snackbarHostState)
}