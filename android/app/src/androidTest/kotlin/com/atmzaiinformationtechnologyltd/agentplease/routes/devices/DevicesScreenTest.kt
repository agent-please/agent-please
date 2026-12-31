package com.atmzaiinformationtechnologyltd.agentplease.routes.devices

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

class DevicesScreenTest {
    @get:Rule
    val composeRule = createComposeRule()

    private val mac = DaemonDevice(
        id = "mac-1",
        role = DaemonDeviceRole.Desktop,
        name = "Studio Mac"
    )

    @Test
    fun connectedDeviceShowsTheDaemonAndConnects() {
        var connected: DaemonDevice? = null
        composeRule.setContent {
            AgentPleaseTheme {
                DevicesContent(
                    state = DevicesMachine.State.Connected(
                        userId = "user-1",
                        devices = listOf(mac)
                    ),
                    onRetry = {},
                    onConnect = { connected = it }
                )
            }
        }

        composeRule.onNodeWithText("Studio Mac").assertIsDisplayed()
        composeRule.onNodeWithText("Online · Agent Please Daemon")
            .assertIsDisplayed()
        composeRule.onNodeWithText("Connect").performClick()
        assertEquals(mac, connected)
    }

    @Test
    fun remoteDeviceShowsTheCurrentTaskAndActivity() {
        val taskId = "task-1"
        composeRule.setContent {
            AgentPleaseTheme {
                RemoteDeviceContent(
                    state = RemoteDeviceMachine.State(
                        device = mac,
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
                        selectedTaskId = taskId,
                        activities = listOf(
                            DaemonActivity(
                                id = "event-9",
                                text = "Build succeeded",
                                isError = false
                            )
                        )
                    ),
                    goal = "",
                    onGoalChange = {},
                    onRetry = {},
                    onTaskSelected = {},
                    onRunTask = {},
                    onStopTask = {},
                    onBack = {}
                )
            }
        }

        composeRule.onNodeWithText("Check the deployment").assertIsDisplayed()
        composeRule.onNodeWithText("Build succeeded").assertIsDisplayed()
        composeRule.onNodeWithText("Connected").assertIsDisplayed()
        composeRule.onNodeWithText("Stop task").assertIsDisplayed()
    }
}