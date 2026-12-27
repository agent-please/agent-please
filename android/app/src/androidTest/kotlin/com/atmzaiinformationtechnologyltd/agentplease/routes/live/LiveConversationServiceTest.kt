package com.atmzaiinformationtechnologyltd.agentplease.routes.live

import android.Manifest
import android.app.PendingIntent
import android.content.Intent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.atmzaiinformationtechnologyltd.agentplease.MainActivity
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LiveConversationServiceTest {
    @Test
    fun foregroundServiceSurvivesBackgrounding() {
        val instrumentation =
            InstrumentationRegistry.getInstrumentation()
        instrumentation.uiAutomation.grantRuntimePermission(
            instrumentation.targetContext.packageName,
            Manifest.permission.RECORD_AUDIO
        )
        val scenario =
            ActivityScenario.launch(
                MainActivity::class.java
            )
        try {
            scenario.onActivity { activity ->
                LiveConversationService.start(activity)
            }
            runBlocking {
                withTimeout(10_000) {
                    LiveConversationService.running.first { it }
                }
            }

            UiDevice.getInstance(instrumentation).pressHome()

            assertTrue(
                LiveConversationService.running.value
            )
            scenario.onActivity { activity ->
                LiveConversationService.stop(activity)
            }
            runBlocking {
                withTimeout(10_000) {
                    LiveConversationService.running.first { !it }
                }
            }
            assertFalse(
                LiveConversationService.running.value
            )
        } finally {
            scenario.close()
        }
    }

    @Test
    fun notificationActionsReachTheLiveMachine() {
        val context =
            InstrumentationRegistry.getInstrumentation().targetContext
        val scenario =
            ActivityScenario.launch(
                MainActivity::class.java
            )
        try {
            scenario.onActivity { activity ->
                LiveConversationService.start(activity)
            }
            runBlocking {
                withTimeout(10_000) {
                    LiveConversationService.running.first { it }
                }
                val toggleMute = async(start = CoroutineStart.UNDISPATCHED) {
                    withTimeout(10_000) {
                        LiveConversationService.actions.first {
                            it == LiveConversationServiceAction.ToggleMute
                        }
                    }
                }
                PendingIntent.getBroadcast(
                    context,
                    0,
                    Intent(LiveConversationService.ACTION_TOGGLE_MUTE)
                        .setPackage(context.packageName),
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        PendingIntent.FLAG_IMMUTABLE
                ).send()
                assertEquals(
                    LiveConversationServiceAction.ToggleMute,
                    toggleMute.await()
                )

                val end = async(start = CoroutineStart.UNDISPATCHED) {
                    withTimeout(10_000) {
                        LiveConversationService.actions.first {
                            it == LiveConversationServiceAction.End
                        }
                    }
                }
                PendingIntent.getBroadcast(
                    context,
                    1,
                    Intent(LiveConversationService.ACTION_END)
                        .setPackage(context.packageName),
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        PendingIntent.FLAG_IMMUTABLE
                ).send()
                assertEquals(
                    LiveConversationServiceAction.End,
                    end.await()
                )
            }
        } finally {
            LiveConversationService.stop(context)
            scenario.close()
        }
    }
}