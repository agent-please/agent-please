package com.atmzaiinformationtechnologyltd.agentplease.app

import android.app.Activity
import android.net.Uri
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.tooling.preview.Preview
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.atmzaiinformationtechnologyltd.agentplease.routes.auth.AuthMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.auth.AuthScreen
import com.atmzaiinformationtechnologyltd.agentplease.routes.auth.liveAuthActors
import com.atmzaiinformationtechnologyltd.agentplease.routes.billing.BillingMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.billing.BillingScreen
import com.atmzaiinformationtechnologyltd.agentplease.routes.billing.playBillingActors
import com.atmzaiinformationtechnologyltd.agentplease.routes.deviceenrollment.DeviceEnrollmentRoute
import com.atmzaiinformationtechnologyltd.agentplease.routes.devices.DevicesRoute
import com.atmzaiinformationtechnologyltd.agentplease.routes.devices.RemoteDeviceRoute
import com.atmzaiinformationtechnologyltd.agentplease.routes.devices.liveDeviceSignalingActors
import com.atmzaiinformationtechnologyltd.agentplease.routes.home.HomeMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.home.HomeScreen
import com.atmzaiinformationtechnologyltd.agentplease.routes.home.liveHomeActors
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationDetailRoute
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ArtifactWorkingFolderDialog
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationHistoryRoute
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationRecord
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationStore
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationHandoffMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ConversationStorageMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.liveConversationStorageActors
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.ManagedConversationStore
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.LiveConversationCoordinator
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.LiveConversationMachine
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.LiveConversationRoute
import com.atmzaiinformationtechnologyltd.agentplease.routes.live.rememberLiveConversationCoordinator
import com.atmzaiinformationtechnologyltd.agentplease.routes.settings.AccountSettingsRoute
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.PasskeyUser
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.SessionCookieJar
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransportActors
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransitionTransportMachine
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.apis.DefaultApi
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.infrastructure.ApiClient
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import okhttp3.OkHttpClient

@Composable
fun AgentPleaseRootRoute(
    deepLink: String?,
    onDeepLinkConsumed: () -> Unit
) {
    val context = LocalContext.current
    val activity = LocalActivity.current
    val scope = rememberCoroutineScope()
    val updateResult = remember {
        MutableSharedFlow<Boolean>(extraBufferCapacity = 1)
    }
    val updateLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult()
    ) { result ->
        updateResult.tryEmit(result.resultCode == Activity.RESULT_OK)
    }
    val appUpdateMachine = remember(activity, updateLauncher, scope) {
        activity?.let {
            AppUpdateMachine(
                actors = liveAppUpdateActors(it, updateLauncher),
                scope = scope
            )
        }
    }
    val snackbarHostState = remember { SnackbarHostState() }
    if (appUpdateMachine != null) {
        LaunchedEffect(appUpdateMachine) {
            appUpdateMachine.send(AppUpdateMachine.Event.Appeared)
            updateResult.collect { accepted ->
                appUpdateMachine.send(
                    AppUpdateMachine.Event.UpdateFlowFinished(accepted)
                )
            }
        }
        AppUpdateNudge(appUpdateMachine, snackbarHostState)
    }
    val sessionCookieJar = remember(context) {
        SessionCookieJar(context.applicationContext)
    }
    val storageMachine = remember(context, scope) {
        ConversationStorageMachine(
            scope = scope,
            actors = liveConversationStorageActors(
                context.applicationContext
            )
        )
    }
    LaunchedEffect(storageMachine) {
        storageMachine.send(
            ConversationStorageMachine.Event.Appeared
        )
    }
    val storageState by storageMachine.state
        .collectAsStateWithLifecycle()
    val artifactFolderLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocumentTree()
    ) { uri ->
        storageMachine.send(ConversationStorageMachine.Event.ArtifactFolderSelected(uri?.toString()))
    }
    val artifactPrompt = storageState.artifact as? ConversationStorageMachine.ArtifactState.NeedsFolder
    if (artifactPrompt != null) {
        ArtifactWorkingFolderDialog(
            reconnect = artifactPrompt.reconnect,
            filename = artifactPrompt.request.filename,
            operation = artifactPrompt.request.operation,
            onChoose = {
                storageMachine.send(ConversationStorageMachine.Event.ArtifactPickerRequested)
                try {
                    artifactFolderLauncher.launch(null)
                } catch (_: android.content.ActivityNotFoundException) {
                    storageMachine.send(ConversationStorageMachine.Event.ArtifactPickerUnavailable)
                }
            },
            onDecline = { storageMachine.send(ConversationStorageMachine.Event.ArtifactDeclined) }
        )
    }
    val handoffMachine = remember(storageMachine, scope) {
        ConversationHandoffMachine(
            scope = scope,
            storageProvider = {
                storageMachine.state.value.activeStore
            }
        )
    }
    val transportActors = remember(context) {
        val clientBuilder = OkHttpClient.Builder()
            .cookieJar(sessionCookieJar)
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .writeTimeout(15, TimeUnit.SECONDS)
        val api = ApiClient(
            baseUrl = "https://api.agentp.lease",
            okHttpClientBuilder = clientBuilder
        ).createService(DefaultApi::class.java)
        TransitionTransportMachine.Actors { request ->
            when (request) {
                is TransitionTransportMachine.HttpRequest.User -> {
                    val response = api.postUserTransition(
                        request.userId,
                        request.request
                    )
                    when {
                        !response.isSuccessful ->
                            TransitionTransportMachine.HttpResponse.HttpError(
                                response.code(),
                                response.errorBody()?.string()
                            )
                        else ->
                            response.body()
                                ?.let(
                                    TransitionTransportMachine
                                        .HttpResponse::UserSuccess
                                )
                                ?: TransitionTransportMachine
                                    .HttpResponse
                                    .EmptyBody(response.code())
                    }
                }
                is TransitionTransportMachine.HttpRequest.Pairing -> {
                    val response = api.postPairingTransition(
                        request.pairingId,
                        request.request
                    )
                    when {
                        !response.isSuccessful ->
                            TransitionTransportMachine.HttpResponse.HttpError(
                                response.code(),
                                response.errorBody()?.string()
                            )
                        else ->
                            response.body()
                                ?.let(
                                    TransitionTransportMachine
                                        .HttpResponse::PairingSuccess
                                )
                                ?: TransitionTransportMachine
                                    .HttpResponse
                                    .EmptyBody(response.code())
                    }
                }
            }
        }
    }
    val deviceSignalingActors = remember(sessionCookieJar) {
        val client = OkHttpClient.Builder()
            .cookieJar(sessionCookieJar)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(20, TimeUnit.SECONDS)
            .build()
        liveDeviceSignalingActors(client)
    }
    val authMachine = remember(activity) {
        AuthMachine(
            actors = liveAuthActors(
                transport = transportActors,
                activityProvider = {
                    activity ?: error("The sign-in screen is not available.")
                }
            ),
            scope = scope
        )
    }
    val authState by authMachine.state.collectAsStateWithLifecycle()
    val navController = rememberNavController()

    LaunchedEffect(authMachine) {
        authMachine.send(AuthMachine.Event.Appeared)
    }

    LaunchedEffect(authMachine, deepLink) {
        if (deepLink != null) {
            authMachine.send(AuthMachine.Event.LinkRequested(deepLink))
            onDeepLinkConsumed()
        }
    }

    val navBackStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = navBackStackEntry?.destination?.route
    val authenticatedUserId =
        (authState as? AuthMachine.State.Authenticated)?.user?.id
    val showBottomNavigation = authenticatedUserId != null &&
        (currentRoute == "root" ||
            currentRoute == "history/{userId}" ||
            currentRoute == "devices" ||
            currentRoute == "settings")
    val managedConversationStore = remember(context.applicationContext) {
        ManagedConversationStore(context.applicationContext)
    }
    val liveConversationCoordinator =
        rememberLiveConversationCoordinator(
            transportActors = transportActors,
            userId = authenticatedUserId ?: "anonymous",
            storageMachine = storageMachine,
            managedConversationStore = managedConversationStore
        )
    val coordinatorState by
        liveConversationCoordinator.state.collectAsStateWithLifecycle()
    val ongoingConversationId =
        when (val current = coordinatorState) {
            is LiveConversationCoordinator.State.Ongoing ->
                current.conversationID
            LiveConversationCoordinator.State.Idle,
            is LiveConversationCoordinator.State.Ended -> null
        }
    DisposableEffect(liveConversationCoordinator) {
        onDispose {
            liveConversationCoordinator.send(
                LiveConversationCoordinator.Event.SessionEnded
            )
        }
    }

    val activeLiveMachine =
        when (val current = coordinatorState) {
            is LiveConversationCoordinator.State.Ongoing -> current.machine
            is LiveConversationCoordinator.State.Ended -> current.machine
            LiveConversationCoordinator.State.Idle -> null
        }
    val activeLiveMachineState by
        remember(activeLiveMachine) {
            activeLiveMachine?.state
                ?: MutableStateFlow(LiveConversationMachine.State.Idle)
        }.collectAsStateWithLifecycle()
    val globalMuteMachine = activeLiveMachine?.takeIf {
        authenticatedUserId != null &&
            currentRoute?.startsWith("live") != true &&
            when (activeLiveMachineState) {
                LiveConversationMachine.State.RequestingPermission,
                is LiveConversationMachine.State.CreatingSession,
                is LiveConversationMachine.State.Active -> true
                else -> false
            }
    }
    val isMicrophoneMuted =
        (activeLiveMachineState as? LiveConversationMachine.State.Active)
            ?.conversation
            ?.microphoneMuted == true

    fun presentLiveConversation(
        presentation: LiveConversationCoordinator.Presentation?
    ) {
        when (val destination = presentation?.destination) {
            is LiveConversationCoordinator.Destination.Conversation ->
                navController.navigate("live") {
                    launchSingleTop = true
                }
            is LiveConversationCoordinator.Destination.Continuation ->
                navController.navigate(
                    "live?context=${Uri.encode(destination.context)}"
                ) {
                    launchSingleTop = true
                }
            null -> Unit
        }
    }

    fun openConversation(
        userId: String,
        conversation: ConversationRecord
    ) {
        if (conversation.id == ongoingConversationId) {
            presentLiveConversation(
                liveConversationCoordinator.send(
                    LiveConversationCoordinator.Event.Open(userId)
                )
            )
        } else {
            navController.navigate(
                "conversation/$userId/${conversation.id}"
            )
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbarHostState) },
        contentWindowInsets =
            WindowInsets.safeDrawing.only(
                WindowInsetsSides.Bottom
            ),
        bottomBar = {
            if (showBottomNavigation) {
                NavigationBar {
                    NavigationBarItem(
                        selected = currentRoute == "root",
                        onClick = {
                            navController.navigate("root") {
                                popUpTo("root") { inclusive = false }
                                launchSingleTop = true
                            }
                        },
                        icon = {
                            Icon(
                                Icons.Filled.Home,
                                contentDescription = null
                            )
                        },
                        label = { Text("Home") }
                    )
                    NavigationBarItem(
                        selected = currentRoute == "history/{userId}",
                        onClick = {
                            navController.navigate(
                                "history/$authenticatedUserId"
                            ) {
                                popUpTo("root")
                                launchSingleTop = true
                            }
                        },
                        icon = {
                            Icon(
                                Icons.Filled.Email,
                                contentDescription = null
                            )
                        },
                        label = { Text("Conversations") }
                    )
                    NavigationBarItem(
                        selected = currentRoute == "devices",
                        onClick = {
                            navController.navigate("devices") {
                                popUpTo("root")
                                launchSingleTop = true
                            }
                        },
                        icon = {
                            Icon(
                                Icons.Filled.Computer,
                                contentDescription = null
                            )
                        },
                        label = { Text("Devices") }
                    )
                    NavigationBarItem(
                        selected = currentRoute == "settings",
                        onClick = {
                            navController.navigate("settings") {
                                popUpTo("root")
                                launchSingleTop = true
                            }
                        },
                        icon = {
                            Icon(
                                Icons.Filled.Settings,
                                contentDescription = null
                            )
                        },
                        label = { Text("Settings") }
                    )
                }
            }
        },
        floatingActionButton = {
            globalMuteMachine?.let { machine ->
                ExtendedFloatingActionButton(
                    onClick = {
                        machine.send(
                            LiveConversationMachine
                                .Event
                                .MicrophoneMuteToggled
                        )
                    },
                    icon = {
                        Icon(
                            imageVector = if (isMicrophoneMuted) {
                                Icons.Filled.MicOff
                            } else {
                                Icons.Filled.Mic
                            },
                            contentDescription = null
                        )
                    },
                    text = {
                        Text(if (isMicrophoneMuted) "Unmute" else "Mute")
                    }
                )
            }
        }
    ) { contentPadding ->
    NavHost(
        navController = navController,
        startDestination = "root",
        modifier = Modifier.padding(contentPadding)
    ) {
        composable("root") {
            AgentPleaseRootScreen(
                authState = authState,
                transportActors = transportActors,
                onAuthEvent = authMachine::send,
                onStartLiveConversation = {
                    presentLiveConversation(
                        liveConversationCoordinator.send(
                            LiveConversationCoordinator.Event.Open(
                                userId = authenticatedUserId ?: "anonymous",
                                startImmediately = true
                            )
                        )
                    )
                },
                onOpenHistory = { userId ->
                    navController.navigate("history/$userId")
                },
                onOpenConversation = { userId, conversation ->
                    openConversation(userId, conversation)
                },
                                onOpenBilling = { userId ->
                                    navController.navigate("billing/$userId")
                },
                conversationStore = storageState.activeStore
            )
        }
        composable(
            route = "live?context={context}",
            arguments = listOf(
                navArgument("context") {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                }
            )
        ) { backStackEntry ->
            val userId = (authState as?
                AuthMachine.State.Authenticated)?.user?.id
                ?: "anonymous"
            val machine = liveConversationCoordinator.activeMachine
            if (machine == null) {
                LaunchedEffect(backStackEntry) {
                    navController.popBackStack()
                }
            } else {
                LiveConversationRoute(
                    machine = machine,
                    transportActors = transportActors,
                    onBack = { navController.popBackStack() },
                    isSignedIn =
                        authState is AuthMachine.State.Authenticated,
                    userId = userId,
                    initialContext = backStackEntry.arguments
                        ?.getString("context")
                )
            }
        }
        composable(
            route = "history/{userId}",
            arguments = listOf(
                navArgument("userId") {
                    type = NavType.StringType
                }
            )
        ) { backStackEntry ->
            val userId = backStackEntry.arguments
                ?.getString("userId")
                .orEmpty()
            ConversationHistoryRoute(
                userId = userId,
                ongoingConversationId = ongoingConversationId,
                onBack = { navController.popBackStack() },
                onOpenConversation = { conversation ->
                    openConversation(userId, conversation)
                },
                conversationStore = storageState.activeStore
            )
        }
        composable(
            route = "conversation/{userId}/{conversationId}",
            arguments = listOf(
                navArgument("userId") {
                    type = NavType.StringType
                },
                navArgument("conversationId") {
                    type = NavType.StringType
                }
            )
        ) { backStackEntry ->
            val userId = backStackEntry.arguments
                ?.getString("userId")
                .orEmpty()
            val conversationId = backStackEntry.arguments
                ?.getString("conversationId")
                .orEmpty()
            ConversationDetailRoute(
                userId = userId,
                conversationId = conversationId,
                conversationStore = storageState.activeStore,
                onBack = { navController.popBackStack() },
                onContinue = { conversation ->
                    presentLiveConversation(
                        liveConversationCoordinator.send(
                            LiveConversationCoordinator.Event.Continue(
                                userId = userId,
                                conversation = conversation
                            )
                        )
                    )
                }
            )
        }
        composable("devices") {
            if (authenticatedUserId != null) {
                DevicesRoute(
                    userId = authenticatedUserId,
                    actors = deviceSignalingActors,
                    onConnect = { device ->
                        navController.navigate(
                            "device/${Uri.encode(device.id)}/${Uri.encode(device.name)}"
                                + "?hostname=${Uri.encode(device.hostname.orEmpty())}"
                        )
                    }
                )
            }
        }
        composable(
            route = "device/{deviceId}/{deviceName}?hostname={hostname}",
            arguments = listOf(
                navArgument("deviceId") {
                    type = NavType.StringType
                },
                navArgument("deviceName") {
                    type = NavType.StringType
                },
                navArgument("hostname") {
                    type = NavType.StringType
                    defaultValue = ""
                }
            )
        ) { backStackEntry ->
            val userId = authenticatedUserId
            if (userId == null) {
                LaunchedEffect(Unit) {
                    navController.popBackStack()
                }
            } else {
                RemoteDeviceRoute(
                    userId = userId,
                    deviceId = backStackEntry.arguments
                        ?.getString("deviceId")
                        .orEmpty(),
                    deviceName = backStackEntry.arguments
                        ?.getString("deviceName")
                        .orEmpty(),
                    hostname = backStackEntry.arguments
                        ?.getString("hostname")
                        .orEmpty(),
                    actors = deviceSignalingActors,
                    onBack = { navController.popBackStack() }
                )
            }
        }
        composable("settings") {
            val authenticatedUser =
                (authState as? AuthMachine.State.Authenticated)?.user
            if (authenticatedUser != null) {
                val settingsScope = rememberCoroutineScope()
                val sessionMachine = remember(authenticatedUser, transportActors, settingsScope) {
                    HomeMachine(authenticatedUser, actors = liveHomeActors(transportActors), scope = settingsScope)
                }
                val sessionState by sessionMachine.state.collectAsStateWithLifecycle()
                LaunchedEffect(sessionState) {
                    if (sessionState == HomeMachine.State.SignedOut) {
                        sessionCookieJar.clear()
                        authMachine.send(AuthMachine.Event.SessionCleared)
                        navController.popBackStack("root", inclusive = false)
                    }
                }
                AccountSettingsRoute(
                    user = authenticatedUser,
                    transportActors = transportActors,
                    onBack = { navController.popBackStack() },
                    onUserUpdated = { updatedUser ->
                        authMachine.send(
                            AuthMachine.Event.UserUpdated(updatedUser)
                        )
                    },
                    onAccountDeleted = {
                        sessionCookieJar.clear()
                        authMachine.send(
                            AuthMachine.Event.SessionCleared
                        )
                        navController.popBackStack()
                    },
                    onBilling = {
                        navController.navigate(
                            "billing/${authenticatedUser.id}"
                        )
                    },
                    storageMachine = storageMachine,
                    handoffMachine = handoffMachine,
                    onSignOut = { sessionMachine.send(HomeMachine.Event.SignOutRequested) },
                    onLinkDevice = {
                        navController.navigate("device-enrollment/${authenticatedUser.id}")
                    },
                    isSigningOut = sessionState is HomeMachine.State.SigningOut,
                    signOutError = (sessionState as? HomeMachine.State.Failed)?.message
                )
            }
        }
        composable(
            route = "billing/{userId}",
            arguments = listOf(
                navArgument("userId") { type = NavType.StringType }
            )
        ) { backStackEntry ->
            val userId = backStackEntry.arguments
                ?.getString("userId")
                .orEmpty()
            val billingActivity = LocalActivity.current
            if (billingActivity != null) {
                val billingScope = rememberCoroutineScope()
                val billingMachine = remember(
                    userId,
                    transportActors,
                    billingActivity
                ) {
                    BillingMachine(
                        actors = playBillingActors(
                            context = billingActivity,
                            activity = billingActivity,
                            transport = transportActors,
                            userId = userId
                        ),
                        scope = billingScope
                    )
                }
                BillingScreen(
                    machine = billingMachine,
                    onBack = { navController.popBackStack() }
                )
            }
        }
        composable(
            route = "device-enrollment/{userId}",
            arguments = listOf(
                navArgument("userId") { type = NavType.StringType }
            )
        ) { backStackEntry ->
            val userId = backStackEntry.arguments
                ?.getString("userId")
                .orEmpty()
            DeviceEnrollmentRoute(
                userId = userId,
                transportActors = transportActors,
                onBack = { navController.popBackStack() }
            )
        }
    }
    }
}

@Composable
fun AgentPleaseRootScreen(
    authState: AuthMachine.State,
    transportActors: TransportActors,
    onAuthEvent: (AuthMachine.Event) -> Unit,
    onStartLiveConversation: () -> Unit,
    conversationStore: ConversationStore? = null,
    modifier: Modifier = Modifier,
    onOpenHistory: (String) -> Unit = {},
    onOpenConversation: (
        String,
        ConversationRecord
    ) -> Unit = { _, _ -> },
    onOpenBilling: (String) -> Unit = {},
    previewHomeState: HomeMachine.State? = null,
    previewBillingState: BillingMachine.State? = null
) {
    if (previewHomeState != null) {
        HomeScreen(
            state = previewHomeState,
            onStartLiveConversation = onStartLiveConversation,
            onOpenHistory = onOpenHistory,
            onOpenConversation = onOpenConversation,
            modifier = modifier,
            billingState = previewBillingState
        )
    } else if (authState is AuthMachine.State.Authenticated) {
        val scope = rememberCoroutineScope()
        val billingActivity = LocalActivity.current
        val billingMachine = remember(
            authState.user.id,
            transportActors,
            billingActivity
        ) {
            billingActivity?.let { activity ->
                BillingMachine(
                    actors = playBillingActors(
                        context = activity,
                        activity = activity,
                        transport = transportActors,
                        userId = authState.user.id
                    ),
                    scope = scope
                )
            }
        }
        val billingState by
            (billingMachine?.state
                ?: MutableStateFlow<BillingMachine.State?>(null))
                .collectAsStateWithLifecycle()

        LaunchedEffect(billingMachine) {
            billingMachine?.send(BillingMachine.Event.Appeared)
        }
        val lifecycleOwner = LocalLifecycleOwner.current
        DisposableEffect(lifecycleOwner, billingMachine) {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_RESUME) {
                    billingMachine?.send(
                        BillingMachine.Event.Appeared
                    )
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)
            onDispose {
                lifecycleOwner.lifecycle.removeObserver(observer)
            }
        }

        HomeScreen(
            state = HomeMachine.State.SignedIn(authState.user),
            conversationStore = conversationStore,
            onStartLiveConversation = onStartLiveConversation,
            onOpenHistory = onOpenHistory,
            onOpenConversation = onOpenConversation,
            modifier = modifier,
            billingState = billingState,
            onOpenBilling = {
                onOpenBilling(authState.user.id)
            }
        )
    } else {
        AuthScreen(
            state = authState,
            onEvent = onAuthEvent,
            modifier = modifier
        )
    }
}

private val previewTransportActors = TransitionTransportMachine.Actors {
    error("Transport is not available in previews.")
}

private val previewUser = PasskeyUser(
    id = "preview-user",
    name = "user-preview-user",
    displayName = "Agent Please user"
)

@Preview(showBackground = true)
@Composable
private fun AgentPleaseRootScreenSignedOutPreview() {
    AgentPleaseTheme {
        AgentPleaseRootScreen(
            authState = AuthMachine.State.Idle,
            transportActors = previewTransportActors,
            onAuthEvent = {},
            onStartLiveConversation = {},
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun AgentPleaseRootScreenSignedInPreview() {
    AgentPleaseTheme {
        AgentPleaseRootScreen(
            authState = AuthMachine.State.Authenticated(previewUser),
            transportActors = previewTransportActors,
            onAuthEvent = {},
            onStartLiveConversation = {},
            previewHomeState = HomeMachine.State.SignedIn(previewUser),
            previewBillingState = BillingMachine.State.Ready(
                wallet = BillingMachine.Wallet(
                    availableCredits = 240,
                    starterCredits = 100,
                    starterGrantedAt = 1_000,
                    updatedAt = 2_000
                ),
                products = emptyList()
            )
        )
    }
}