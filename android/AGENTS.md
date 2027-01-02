# Agent Please Android

Native Android shell for Agent Please. Kotlin, Jetpack Compose, Material 3, and
state machines mirroring the web/iOS architecture. The release application ID is
`com.atmzaiinformationtechnologyltd.agentplease`; debug appends `.debug`, uses
the `Agent Please Debug` launcher label, and installs alongside production with
separate app data, matching the iOS debug flow.

## Source layout

Mirror the web route hierarchy and iOS feature folders:

- `MainActivity.kt` — activity entry point, deep links, and composition root.
- `app/AgentPleaseRootScreen.kt` — root navigation and machine composition. The root Scaffold consumes only bottom insets; each destination's Scaffold/TopAppBar owns the top inset so status-bar padding is not applied twice.
- `app/AppUpdateMachine.kt` — Play flexible-update state machine and I/O actors.
- `app/AppUpdateNudge.kt` — dismissible update/restart snackbar UI and preview.
- `routes/auth/` — auth machine, actors, passkey ceremonies, QR scanner.
- `routes/home/` — signed-in home machine and screen. Home uses native Material 3 filled and tonal icon actions for Talk, Link, and Settings in a bottom bar at the trailing edge above native bottom navigation, an inline history link, and a short credits header that preserves system insets. Bottom navigation remains native.
- `routes/deviceenrollment/` — device-linking route, pairing machine, QR rendering, screen.
- `routes/devices/` — connected-devices tab and remote daemon control. `DevicesMachine` opens the authenticated signaling socket and filters `presence` to online desktop daemons. `RemoteDeviceMachine` opens a controller socket for the selected device, subscribes to its journal, and sends targeted `agent.command` frames. It lists/loads daemon-owned conversations, renders their transcripts, and sends follow-up turns; each conversation contains task runs whose snapshots and activity remain available as run detail. `DevicesScreen.kt` renders the list and remote session, including the confirmed daemon update prompt and install progress/results. Older task-only daemons keep the legacy task UI. The wire protocol mirrors `daemon-shared/protocol`, not the legacy direct-WebRTC path.
- `routes/billing/` — `BillingMachine` and `BillingScreen` for the read-only balance plus Google Play Billing consumable credit top-ups. `playBillingActors` owns the BillingClient connection, product queries, purchase listener, and server verification. Purchases use the SHA-256 obfuscated account id, and the server verifies and consumes the purchase before credits are granted. Store product queries are best-effort so the balance remains visible when Play Billing is unavailable.
- `routes/settings/` — WebAuthn account metadata editing and confirmed account deletion. Follow [Android's Settings guide](https://developer.android.com/design/ui/mobile/guides/patterns/settings): Material category rows open subscreens, and app-bar and system Back return to the overview. `AccountSettingsMachine` writes one user-entered value to both `user.name` and `user.displayName`, then sends `SignalCurrentUserDetailsRequest` on Android 15+ where Credential Manager supports it; the signal is account-wide and best-effort, not a per-passkey rename. The value is not a uniqueness key. Deletion calls `account.delete`, removes the user's local `conversations.json` records, clears the shared `SessionCookieJar`, and returns the root auth machine to signed-out.
- `routes/live/` — `LiveConversationMachine.kt` owns state, transitions, transport actors, and audio actors; `LiveConversationScreen.kt` is the UI. `LiveConversationService` publishes a media notification and an active `MediaSession` with Mute/Unmute and stop controls. Those controls dispatch into the same live machine, and the service never owns mute or conversation state. `FeedbackMachine.kt` owns the voice-triggered bug report, feature request, or general feedback form and authenticated submission; `FeedbackSheet.kt` is its native confirmation dialog with the `FeedbackKind` selector and public-GitHub warning. The live machine emits `submit_feedback` tool calls through `onToolCall`, and `FeedbackMachine` resolves the tool call after submission, cancellation, or failure so the provider is never left waiting. Transcript fragments from one speaker form one bubble per turn; the transcript scrolls independently and follows new text while the call controls stay pinned below it. `ConversationStorageMachine` owns managed versus working-directory storage and the active `ConversationStore`; managed storage uses app-private `conversations.json`, while the working-directory backend stores timestamped conversation folders through the Storage Access Framework. `ConversationHistoryMachine` owns recent-first list/delete state, and the history/detail composables use it for local transcript review and deletion. `FolderSharingMachine` owns temporary conversation-scoped folder grants, and `ConversationHandoffMachine` owns versioned single-writer export/import. Continuing starts a new live session with a bounded recent transcript passed as `LiveSessionRequest.context`. Microphone mute is part of the active `Conversation` and drops `SendAudio` effects without stopping capture or transport; every active state exposes the Mute/Unmute control. The machine owns background audio through session-creation and stop effects; `LiveConversationService` is a `microphone|mediaPlayback` foreground service started by an effect and stopped on every conversation exit path, so the microphone and voice playback continue when another app is in the foreground. `VisualCaptureMachine.kt` owns screen/camera state, and `VisualCaptureScreen.kt` renders the controls and CameraX preview. Screen sharing uses MediaProjection with a separate media-projection foreground service; camera sharing uses CameraX and is foreground-only. Both sample 1 FPS JPEG frames that flow through `LiveConversationMachine.Event.VisualFrameCaptured` to relay `input_video`; camera switching rebinds CameraX. The visual state remains `Starting` until the first frame arrives, so a camera switch cannot race the camera's initial open; frames are stamped with the capture generation and emitted only while the machine is `Active`, with stale frames dropped rather than drained as cleanup. The layout places the landscape visual preview above the flexible transcript and pins the controls below it. The preview center-crops the portrait camera feed to fill the landscape panel; captured JPEG frames keep the full portrait image for the agent. Tests are separate.
- `res/mipmap-anydpi/ic_launcher*.xml` and `res/drawable/ic_launcher_*.xml` — the launcher uses the approved panda-face adaptive icon: a teal background and the transparent foreground in `drawable-xxxhdpi/ic_launcher_foreground_image.png` (face ≈ 69% of the visible icon). Do not zoom this foreground: the drawer icon's current scale is the approved one.
- `res/mipmap-anydpi/ic_splash.xml` — separate adaptive icon used only by `android:windowSplashScreenAnimatedIcon`. Android 12+ zooms the splash icon ~1.5x beyond the launcher scale, which clipped the ears when both shared one foreground; `drawable-xxxhdpi/ic_splash_foreground_image.png` is the same face pre-zoomed to compensate, so the splash shows the full face. There is no splash-screen library or custom splash UI. Regenerate both foregrounds from `brand/explorations/nano-banana-3-panda-face-icons-01/` (sizing recorded in its manifest) when the brand mark changes.
- `shared/transport/` — generated OpenAPI bindings and the transition transport. `SessionCookieJar` persists cookies in the `agent_please_session` shared preferences; `res/xml/data_extraction_rules.xml` and `backup_rules.xml` exclude that store and `conversations.json` from cloud backup and device transfer so session tokens and transcripts do not migrate through Android backup. Settings links the public privacy, terms, account-deletion, and support pages.
- `shared/theme/` — brand-token Material color schemes.
- `components/atoms|organisms/` — reusable native controls, promoted only after
  a second consumer exists. Route-specific UI stays in its route folder.

## State machines

Every lifecycle uses the same explicit XState model as the web and iOS apps:
nested `State`, `Event`, `Effect`, `Transition`, and `Actors` types; a pure
`transition(from:on:)`; and a single `send(event)` entry point. State-specific
payloads live in the state variants. The machine executes effects through its
`Actors`, which are thin I/O wrappers only.

Do not add helper functions for state, mapping, or formatting logic. Inline
`when` expressions and calculations at the call site; decisions belong in
transition cases, and side effects belong in the machine's effect loop. Pure
data conversions may be value-type methods. Composable decomposition is allowed
only for UI structure.

A cluster of mutable variables kept consistent by functions, or functions whose
main job is to mutate those variables, is an unmodelled state machine. Replace it
with states, events, payloads, and context. Prefer message passing between
machines and actors over shared mutable flags; never duplicate state in an
actor or resource object merely because it is convenient.

Compose machines at the call site, in the composable that uses them. There are
no ViewModels, DI containers, or service locators. Pass `Context`, `Activity`,
and other platform capabilities directly into the actor factory at the
composition site. `remember` scopes the machine to the composition; `LaunchedEffect`
sends the initial event.

Tests drive the real machines through `send()` with actor lambdas colocated in
the test file. Do not create a shared fake store that reimplements persistence
or production state.

## API bindings

`app/openapi.yaml` symlinks the backend's contract. The OpenAPI Generator Gradle
plugin generates the full Kotlin client into `app/build/generated/openapi` at
build time; never hand-write parallel DTOs. The generated client uses Retrofit,
OkHttp, and Gson because the generator's kotlinx.serialization output cannot
compile its `@Contextual Any` empty-payload fields. App-owned models still use
kotlinx.serialization.

`TransitionTransportMachine` owns request construction, generated oneOf
mapping, and upstream error mapping as an `Idle → Sending → Succeeded/Failed`
machine. Callers invoke its `perform` entry points directly; the OkHttp actor is
built in `AgentPleaseRootRoute` and passed to the feature machines. There is no
transport wrapper or service locator.

Live sessions are created by sending `live.session.requested` through the
existing `/user/{userId}/transition` endpoint, not a separate live API base
URL. `LiveConversationMachine` owns the transport lifecycle; relay, AWS, and
WebRTC transports are raw I/O adapters that emit opened/message/closed/failed
events and leave connection-state decisions to the machine.

`SessionCookieJar` is a `CookieJarMachine` with `Restoring`/`Ready` states and
persistence/delivery effects; the OkHttp `CookieJar` is only its adapter. Sessions persist in private
`SharedPreferences`.

## Passkeys and device linking

Credential Manager handles registration and authentication with relying party
`agentp.lease`. `AuthMachine.kt` owns every ceremony state, its ceremony types,
and the actor factory that performs the platform calls. Android produces
`android:apk-key-hash:<sha256>` WebAuthn origins, so the Worker must include
those origins in `WEBAUTHN_ANDROID_ORIGINS` (comma-separated).

The web app serves `/.well-known/assetlinks.json` with both the release and
`.debug` package names and their shared signing-certificate fingerprints for app
links and passkeys. Keep the local debug keystore fingerprint for Android Studio
builds, and include the upload and Play App Signing fingerprints for release;
otherwise the corresponding passkey ceremonies will not verify.

Credential Manager's Signal API is available on Android 15+ (API 35) with credentials 1.6.0+. `SignalCurrentUserDetailsRequest` carries `rpId`, the base64url-encoded user handle, `user.name`, and `user.displayName`; the user handle is the UTF-8 bytes of the stable user id, matching registration. Provider updates are best-effort and rate-limited, and there is no per-credential native rename API.

`MainActivity` handles `https://agentp.lease/link` app links and forwards the
URL to `AuthMachine` as a `LinkRequested` event. Pairing codes normalize to the
same word-code form as web/iOS.

## UI

Use native Material 3 controls and platform behavior; do not build custom
lookalikes for uniformity. Brand tokens come from
`brand/tokens/agent-please.tokens.json`, and Agent P artwork is
exported into `app/src/main/res/drawable-nodpi/`. The current `agent_p` image is
the 3D welcome pose exported from
`brand/explorations/nano-banana-3-poses-01/`; keep flat SVG for
icons rather than screen illustrations.

Every screen and component file includes `@Preview` coverage using explicit
machine states and offline fixtures. Camera/permission lifecycle belongs to
`QrCodeScannerMachine`; the Compose component only supplies the native preview
surface and permission launcher.

`AgentPleaseRootRoute` owns the Navigation Compose back stack. Route-level
Done/Close actions must call the route's `onBack` (which pops the stack), not only
send a machine event that resets the screen in place. System back and top-bar
back must reach the same destination. Signed-in top-level routes (`root`,
`history/{userId}`, `devices`, `settings`) share a `Scaffold` bottom
`NavigationBar`; it is hidden on live, conversation-detail, device-enrollment,
and remote-device routes. The signed-in
home includes recent conversations, and the `history/{userId}` and
`conversation/{userId}/{conversationId}` routes open the full list and transcript
detail. The live route accepts an optional `context` query argument for
continuation. Talk and Continue start the microphone permission and connection
flow directly. A restored live route without a conversation returns to the
previous screen without starting the microphone. An ended transcript
fills the space above the pinned Again and Close actions.

## Build and test

Working-folder labels come from the storage provider's [`DocumentFile.getName()`](https://developer.android.com/reference/androidx/documentfile/provider/DocumentFile#getName()), not the opaque tree URI. Refresh cached labels when restoring an accessible grant.

Home, History, and conversation details read from the same active store. Android
writes compact JSON Lines for new transcripts and can read older Android logs
with pretty-printed records. Sign out belongs in Settings, not Home.

Conversation shares use the same provider display name and retain the picker URI
only for the active conversation. After the grant is registered, announce its
logical ID to the live model; never send the Android URI. Azure WebRTC uses
`conversation.item.create` and `response.create`, while the Gemini relay uses
`input_text`.

`save_artifact` saves UTF-8 text only to the active conversation's `artifacts/`
subfolder in the working folder. It accepts a single filename and never
overwrites an existing file. When the folder is missing or its grant is lost,
the storage machine prompts after the tool call and resumes only after Android's
[directory picker](https://developer.android.com/training/data-storage/shared/documents-files#grant-access-directory)
and storage migration succeed. Closing the conversation discards the pending save.
`update_artifact` uses the same filename and UTF-8 content contract, but only
replaces an existing file in that conversation's artifacts folder. Live tool
starts and observed outcomes appear inline and persist as `{role:"tool",text}`
records. The text uses fixed action and outcome labels, not arguments or tool
results, and is excluded from the model's continuation context.

Java 25 is declared in the root `mise.toml`. The Android SDK is discovered from
`ANDROID_HOME`, `~/Library/Android/sdk` (macOS), or `~/Android/Sdk` (Linux).

From this directory:

- `./gradlew :app:assembleDebug`
- `./gradlew :app:testDebugUnitTest`
- `./gradlew :app:connectedDebugAndroidTest` (emulator or connected device)

From the repository root:

- `mise run agent-please-android-build`
- `mise run agent-please-android-test`
- `mise run agent-please-android-checks`
- `mise run agent-please-android-ui-test`
- `mise run agent-please-android-emulator`
- `mise run agent-please-android-emulator-pin`

Unit tests cover every meaningful machine transition, visual frame transport,
background-audio lifecycle effects, and the generated transport's
request/response mapping. Instrumentation tests cover the native visual
controls, real CameraX frame capture, preview streaming and camera switching,
the foreground service surviving backgrounding, and real MediaProjection
capture including background continuation. The MediaProjection test drives
the system permission dialog and uses the debug-only
`ScreenCaptureTestActivity`; no signing-in is required. The debug APK is
`app/build/outputs/apk/debug/app-debug.apk`.

**Play Billing testing (Hard Rule).** Android Studio installs the `.debug`
application ID, which is not registered in Play Console, so Play Billing and
Play in-app updates cannot run from that build. Use the signed build installed
from the internal testing track for store flows; the production package then
uses the account that downloaded it. License testers are configured in Play
Console (`Setup > License testing`). With multiple Google accounts, confirm the
Play Store account via its profile UI; do not guess. For end-to-end distribution
testing, install the signed build from the internal testing track instead of
ADB. See [Google's billing test setup](https://developer.android.com/google/play/billing/test/setup).

**Zero warnings and errors is required on every change.** Run
`mise run agent-please-android-checks` (which also runs `lintDebug`) before
considering work complete, and fix every Kotlin, lint, and generated-code
warning at its source rather than suppressing it.

## Emulator validation

For a stalled voice session, filter Android Studio Logcat by `AgentPleaseLive`
on the debug build. It records provider selection, transport and state changes,
mute toggles, and tool dispatch and response attempts without recording audio,
transcript text, tool arguments, or file contents.

`agent-please-android-emulator` starts the `Resizable_Experimental` AVD with
Quick Boot enabled. Do not pass `-no-snapshot-save`, `-wipe-data`, or a different
GPU renderer: those force cold boots and discard the state that makes passkey
validation repeatable. Let the emulator shut down normally so its snapshot is
saved, then reuse the same AVD.

`agent-please-android-emulator-pin` sets the emulator-only test PIN to `1234`
and wakes the device. For passkey testing, enroll a fingerprint once through
Settings -> Security & privacy -> Device unlock -> Fingerprint, then use the
emulator's Extended controls -> Fingerprint -> Touch sensor (or
`adb -e emu finger touch 1`, followed by `adb -e emu finger remove 1` during
enrollment). The virtual touch sensor is the Android equivalent of the iOS
simulator Face ID automation.