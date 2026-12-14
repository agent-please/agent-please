package com.atmzaiinformationtechnologyltd.agentplease.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AppUpdateMachineTest {
    private val availableUpdate = AppUpdateMachine.StoreUpdate(
        isUpdateAvailable = true,
        availableVersionCode = 7,
        isFlexibleUpdateAllowed = true,
        installStatus = AppUpdateMachine.StoreInstallStatus.UNKNOWN
    )

    @Test
    fun appearedChecksForAnUpdate() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Idle,
            AppUpdateMachine.Event.Appeared
        )

        assertEquals(AppUpdateMachine.State.Checking, transition.state)
        assertEquals(
            AppUpdateMachine.Effect.CheckForUpdate,
            transition.effect
        )
    }

    @Test
    fun availableFlexibleUpdateShowsTheNudge() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Checking,
            AppUpdateMachine.Event.CheckSucceeded(availableUpdate)
        )

        assertEquals(
            AppUpdateMachine.State.Available(7),
            transition.state
        )
        assertNull(transition.effect)
    }

    @Test
    fun unavailableUpdateIsUpToDate() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Checking,
            AppUpdateMachine.Event.CheckSucceeded(
                availableUpdate.copy(
                    isUpdateAvailable = false,
                    availableVersionCode = 0
                )
            )
        )

        assertEquals(AppUpdateMachine.State.UpToDate, transition.state)
    }

    @Test
    fun updateWithoutFlexibleSupportIsNotNudged() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Checking,
            AppUpdateMachine.Event.CheckSucceeded(
                availableUpdate.copy(isFlexibleUpdateAllowed = false)
            )
        )

        assertEquals(AppUpdateMachine.State.UpToDate, transition.state)
    }

    @Test
    fun inProgressDownloadResumesObservation() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Checking,
            AppUpdateMachine.Event.CheckSucceeded(
                availableUpdate.copy(
                    installStatus =
                        AppUpdateMachine.StoreInstallStatus.DOWNLOADING
                )
            )
        )

        assertEquals(
            AppUpdateMachine.State.Downloading(7),
            transition.state
        )
        assertEquals(
            AppUpdateMachine.Effect.ObserveInstallStatus,
            transition.effect
        )
    }

    @Test
    fun updateRequestStartsTheFlexibleFlow() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Available(7),
            AppUpdateMachine.Event.UpdateRequested
        )

        assertEquals(AppUpdateMachine.State.Starting(7), transition.state)
        assertEquals(
            AppUpdateMachine.Effect.StartFlexibleUpdate,
            transition.effect
        )
    }

    @Test
    fun failedStartReturnsToTheSameNudge() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Starting(7),
            AppUpdateMachine.Event.StartUpdateCompleted(false)
        )

        assertEquals(AppUpdateMachine.State.Available(7), transition.state)
    }

    @Test
    fun acceptedFlowObservesTheDownload() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Starting(7),
            AppUpdateMachine.Event.UpdateFlowFinished(true)
        )

        assertEquals(
            AppUpdateMachine.State.Downloading(7),
            transition.state
        )
        assertEquals(
            AppUpdateMachine.Effect.ObserveInstallStatus,
            transition.effect
        )
    }

    @Test
    fun cancelledFlowDismissesTheNudge() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Starting(7),
            AppUpdateMachine.Event.UpdateFlowFinished(false)
        )

        assertEquals(AppUpdateMachine.State.Dismissed, transition.state)
    }

    @Test
    fun downloadedUpdateOffersRestart() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Downloading(7),
            AppUpdateMachine.Event.InstallStatusChanged(
                AppUpdateMachine.StoreInstallStatus.DOWNLOADED
            )
        )

        assertEquals(AppUpdateMachine.State.Downloaded, transition.state)
    }

    @Test
    fun restartCompletesTheFlexibleUpdate() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Downloaded,
            AppUpdateMachine.Event.RestartRequested
        )

        assertEquals(AppUpdateMachine.State.Completing, transition.state)
        assertEquals(
            AppUpdateMachine.Effect.CompleteUpdate,
            transition.effect
        )
    }

    @Test
    fun dismissingTheNudgeKeepsTheAppUsable() {
        val transition = AppUpdateMachine.transition(
            AppUpdateMachine.State.Available(7),
            AppUpdateMachine.Event.Dismissed
        )

        assertEquals(AppUpdateMachine.State.Dismissed, transition.state)
        assertNull(transition.effect)
    }
}