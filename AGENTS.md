# Agent Please

This is the standalone home for Agent Please:

- `web/` — SvelteKit application.
- `durable-object/` — Worker and Durable Object backend.
- `ios/` — native iOS shell.
- `android/` — native Android shell.
- `macos-desktop/` — native Swift/SwiftUI macOS app with its own Xcode project and feature package.
- `swift-shared-packages/` — shared Swift packages for Apple apps, including the direct-device WebRTC transport.
- `windows-desktop/` — native Rust/WinUI Reactor app.
- `linux-desktop/` — native Rust egui/eframe app.
- `macos-daemon/`, `linux-daemon/`, `windows-daemon/` — platform-specific Rust daemon projects. Each has its own Cargo manifest, lockfile, service integration, and OS actors.
- `daemon-shared/` — platform-neutral daemon protocol, state machines, runtime, transport, and auth. Code lives here only when it is genuinely identical across all three platforms.
- `brand/` — cross-platform brand strategy, design tokens, source artwork, motion contracts, and generation prompts.
- `store/` — store-submission assets and release automation.

The repository is MIT licensed. Local workflows are declared in `mise.toml` and `mise/tasks/`. Cluster-specific deployment declarations and image automation remain in `saikat-kubernetes-cluster` under `kubernetes/apps/agent-please-*`; builds consume this repository's `web/Dockerfile.buildkit`.

Read `brand/AGENTS.md` before changing product UI or creating brand assets.

## Versioning

Start every App Store or Google Play production release by publishing a GitHub Release for the approved platform only. Use its platform-specific tag and the exact approved commit. The workflow prepares the store draft; the operator sends it for review. Internal testing uploads are not production releases.

Before publishing an iOS GitHub Release, verify the matching build from the approved commit was uploaded by the internal TestFlight workflow. Production attaches that processed build without uploading it again.

App Store “What's New” notes must be emoji-free; Google Play notes may use emoji. To resume a failed iOS draft workflow after fixing the tooling on `main`, dispatch it with the already-published release tag instead of moving the tag.

`VERSION` is the single release number: a monotonically increasing integer, not semver. Increment it once per release. Android uses it for both `versionCode` and `versionName`; the iOS release task uses it for both `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. Keep the value aligned across iOS and Android so the update nudge can compare integers directly.

The internal-release workflow reserves the current `VERSION`, commits the next integer with `[skip ci]`, builds both platforms with the reserved value, and uploads Android to Play internal testing and iOS to TestFlight. Do not bump `VERSION` manually in a feature commit; a release consumes the reserved value even if a platform upload fails, and the next push releases the next integer. CI calls `mise run agent-please-android-internal-release` and `mise run agent-please-ios-release`; run the same tasks locally. Android uses fastlane `supply` with `PLAY_SERVICE_ACCOUNT_JSON` or `PLAY_SERVICE_ACCOUNT_JSON_FILE`; set `PLAY_VALIDATE_ONLY=true` to validate without publishing. iOS accepts `APP_STORE_CONNECT_API_PRIVATE_KEY` or `APP_STORE_CONNECT_API_KEY_PATH`; set `AGENT_PLEASE_RELEASE_DRY_RUN=true` to archive without uploading. The workflow authenticates with the `ANDROID_UPLOAD_KEYSTORE_BASE64`, `ANDROID_UPLOAD_KEYSTORE_PASSWORD`, `PLAY_SERVICE_ACCOUNT_JSON`, and `APP_STORE_CONNECT_API_*` repository secrets; the Play service account must have Agent Please testing-track and production draft-release access. The Google Play Android Developer API must stay enabled on GCP project `saikat-1-510608`. `Info.plist` declares `ITSAppUsesNonExemptEncryption=false` because the app uses only Apple's exempt platform encryption (HTTPS, WebRTC, Keychain, passkeys); revisit it before adding any non-exempt cryptography.

Store submissions are created by separate `release-android.yml` and `release-ios.yml` workflows triggered by GitHub releases tagged `android-v<VERSION>` and `ios-v<VERSION>` respectively. The tag suffix is the build version. The workflows generate short emoji-led release notes from commits since the last non-draft Play production version or the last App Store `READY_FOR_SALE`/`READY_FOR_DISTRIBUTION` version, using the configured Azure thinking model (`gpt-6.2-sol`) through `store/store-release.mjs`. The release-notes task is available as `mise run agent-please-release-notes -- <android|ios> <tag> <version>` and requires `THINKING_AZURE_CLIENT_ID`, `THINKING_AZURE_CLIENT_SECRET`, and `THINKING_AZURE_TENANT_ID`; the store queries use the existing Play and App Store credentials.

Android release builds use the AGP 9.3+ `optimization { enable = true }` DSL with the default R8 rules and obfuscation. This follows Android's release-build guidance; optimization is off by default and must be explicitly enabled. Keep rules belong in the release variant's `.keep` source set only when a tested runtime issue requires one. The build also requests `FULL` native symbol metadata and creates a Play-compatible archive from the merged native libraries. Java/Kotlin crash deobfuscation uses `app/build/outputs/mapping/release/mapping.txt`; native crash symbolication uses `native-debug-symbols.zip`. Both are uploaded through fastlane/the production-draft task and retained as GitHub Actions artifacts. Several AARs ship pre-stripped `.so` files, so the native archive is the best available symbol source and cannot restore metadata those dependencies never shipped. The production draft task uses `PLAY_RELEASE_NOTES_FILE` and commits the Play edit for review without starting a rollout; this app sends committed changes for review automatically, and `ERROR_IF_IN_REVIEW` prevents overwriting an existing review. The iOS task archives and uploads a TestFlight build, creates or updates an editable App Store version, copies the previous localization metadata, attaches the processed build and `whatsNew`, and leaves the final submission to the operator. Use `PLAY_VALIDATE_ONLY=true` to validate the Play edit without committing it. Release-management tasks are mirrored in the parent repository's `mise/tasks/agent-please-release.toml`.

The iOS production draft sets Apple's [`releaseType: AFTER_APPROVAL`](https://developer.apple.com/documentation/appstoreconnectapi/appstoreversionupdaterequest/data-data.dictionary/attributes-data.dictionary) on new and existing editable App Store versions. The operator still submits the draft for review, but Apple releases the version automatically after approval. Versions already in review or awaiting manual release are not changed by the workflow.

The target macOS distribution is a Store-listed SwiftUI app with full web/mobile feature parity, plus the separately installed Agent Please Daemon described below. The Store app uses StoreKit; the daemon uses web billing and Developer ID signing/notarization. The current combined app and `macos-v<VERSION>` direct-release workflow are a migration baseline, not the target product. Do not ship them as the long-term Store app.

Local release tooling: `ruby store/android-production-draft.test.rb`, `node --test store/store-release.test.mjs`, `mise run agent-please-release-notes`, `mise run agent-please-android-production-draft`, and `mise run agent-please-ios-production-draft`. The production draft tasks require a completed build for the same version and the same credentials as the release workflows. Play permits only one open edit per service account: do not run Play upload or validation tasks concurrently with another release job, because opening one edit expires the other and fails its upload.

## Rust test organization

Colocate Rust unit tests with the code they exercise in a
`#[cfg(test)] mod tests` module in the same file. Use `tests/` only for
integration tests that exercise a public cross-crate contract. Migrate existing
`*.test.rs` files when their owning source file is touched.

## Desktop daemons and Store clients

macOS and Windows each have two products:

- **Agent Please for macOS / Windows** is a Store-listed native app with full
  web/mobile feature parity and first-party Store billing. It is useful without
  a daemon.
- **Agent Please Daemon** is an independently installed product for local,
  long-running work that continues while the user is away or disconnected.
  Documentation, download links, Store listings, and update surfaces must say
  this explicitly; the daemon is not an installer for the Store app and the
  Store app must not depend on it for its baseline features.

The daemon has three platform-specific Rust implementations: macOS, Linux, and
Windows. Share a crate only when the code is platform-neutral and genuinely the
same on all three; acceptable duplication is preferable to a premature
abstraction. Prefer plain Rust types, functions, and explicit state machines
over custom macros or macro DSLs. Avoid platform-specific macros; use ordinary
target-specific crates and modules. Existing derive macros are allowed only
where the dependency makes them necessary. Every stateful lifecycle uses the
repository's explicit state/event/effect model. The programming model is UI +
statecharts: non-UI behavior is owned by interoperating state machines, and UI
renders snapshots and sends events. Platform actors perform one effect and
return an event; they never own loops, polling, counters, or lifecycle
decisions. Pure calculations are inlined in transitions or value types. Use
Jiff for new Rust date/time code, not Chrono; migrate existing Chrono call sites
when their owning file is touched, except the isolated OpenAPI-generated model
boundary until the generator can emit Jiff.

Daemons run with the full authority of the signed-in OS user, without an
additional workspace or command sandbox. macOS uses a per-user LaunchAgent,
Windows a logon-session process, and Linux a system service that runs as the
installing user and starts at boot. Desktop control is available only when a
Wayland session exists; otherwise the same daemon runs headlessly. OS
permissions such as macOS Accessibility/Screen Recording and Windows desktop
integrity still apply.

Daemon control is remote-first with no local IPC surface: no XPC, Unix-domain
socket, named-pipe, or loopback-listener dependency between the UI and daemon.
The daemon connects outbound to the authenticated control plane for identity,
presence, device discovery, and transport. Clients on any device attach to it
and resubscribe from their last event cursor. The first vertical slice uses the
authenticated WebSocket relay because it is the smallest cross-platform
implementation; the wire protocol is transport-independent so direct WebRTC
can replace it later if privacy or latency requires. Relay payloads pass through
the backend and must be disclosed accurately in privacy documentation. A
running daemon task continues if every client disconnects.

Do not confuse full user authority with unauthenticated control. Every control
channel must authenticate and authorize the user/device, use replay protection
and idempotent commands, and produce an audit trail. Model safeguards are not
a security boundary, especially for unattended operation. Preserve the
existing explicit confirmations for credentials/biometrics, purchases, and
other unsafe actions.

The daemon owns the canonical durable task/session journal. A client can detach
and resume from its cursor; only one controller may issue commands for a task
at a time, while additional clients may observe. Stop and update requests are
idempotent and must not be reported as successful until the daemon acknowledges
them.

Daemon upgrades are user-initiated. The UI prompts when an update is available;
the user explicitly accepts that active processes will be interrupted, then
the daemon stops work, persists its journal, verifies and installs the update,
and restarts. The user starts or resumes interrupted work explicitly in the
first version; automatic resumption is deferred until there is demand.

### Daemon installation and service registration

The default install is per-user, never a privileged service. The public
commands are:

```sh
curl -fsSL https://agentp.lease/install/macos | sh
curl -fsSL https://agentp.lease/install/linux | sh
```

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://agentp.lease/install/windows | iex"
```

The canonical installers live in `macos-daemon/install.sh`,
`linux-daemon/install.sh`, and `windows-daemon/install.ps1`. The web routes
serve those same files, so the website, README, and documentation never drift
into separate copies. Installers download versioned GitHub Release artifacts,
verify their SHA-256 checksum, install the binary, and register the per-user
service. `AGENT_PLEASE_DAEMON_VERSION` selects a `daemon-v<version>` release and
`AGENT_PLEASE_INSTALL_DIR` overrides the binary directory.

macOS releases also publish `AgentPleaseDaemon-macOS.dmg`, a signed and
notarized Apple Silicon installer bundle. Intel Macs are not a supported daemon
release target. The website's `/install/macos/download` route redirects to the
latest DMG. Its installer app copies the daemon to
`~/Library/Application Support/Agent Please/Daemon`, runs `login` and
`approve-remote-access`, installs the menu-bar status app at
`~/Applications/Agent Please Daemon Status.app`, registers the per-user
LaunchAgent, and launches the status app; there is no Terminal step. The shell
installer at `/install/macos` remains the terminal alternative and rejects
Intel Macs explicitly. The status app uses a same-user local socket to show
the daemon's relay state, hostname, version, active tasks, errors, and
available updates, and to request reconnect or update. It is a separate native
Swift app so the daemon remains a headless LaunchAgent; it registers its login
item with `SMAppService`. On macOS 26+, users may need to allow it under
System Settings → Menu Bar.
`macos-daemon/scripts/package-installer.sh` builds the app and DMG;
`agent-please-macos-daemon-package` runs it through mise. The macOS release
archive contains both the daemon and status app so the updater can verify and
replace both; the updater checks each bundle with `codesign` before installing.

For local status-app work, `mise run
agent-please-macos-daemon-status-debug-run` builds the debug daemon, starts it
with `.daemon-debug/macos`, and launches `Agent Please Daemon Status
Debug.app` from `.daemon-debug/status`. The debug app has the `.debug` bundle
identifier, uses the debug socket and localhost web/API URLs, never registers a
login item, and disables update actions, so it can run beside the production
status app without replacing it. Run `agent-please-macos-daemon-debug-install`
once to sign in and approve remote access; use
`agent-please-macos-daemon-status-debug-stop` to stop only the debug status
app. `AGENT_PLEASE_STATUS_CHANNEL=debug` selects the debug app in
`statusbar/scripts/build-app.sh`. Production status apps are built only by the
signed/notarized release workflow and installed from the official DMG or
GitHub Releases.

Linux uses the same channel model as macOS. Debug installs use
`.daemon-debug/linux`, `agent-please-daemon-debug.service`, the
`desktop-session-debug` credential account, and their own device id. Production
uses `~/.local/share/agent-please/daemon`, `agent-please-daemon.service`, the
production credential account, and a different device id, so both can run side
by side. `agent-please-linux-daemon-release` tags the shared daemon release and
publishes the Linux x86_64 and aarch64 artifacts. The Linux shell installer
runs `login` and `approve-remote-access` before registering the service, same as
macOS. The Windows PowerShell installer performs the same two steps before
creating the logon task.

Production daemons check the shared GitHub `releases/latest` on launch and
every six hours. Web, iOS, and Android Devices show the available release and
send `update_install` only after the user confirms. The daemon then stops active
tasks, downloads its platform archive, verifies the published SHA-256 checksum,
replaces the executable, journals progress, and restarts through its service
manager. Update events are replayed only while they are newer than the running
release, so an installed update does not keep prompting after the restart.
Development builds use `CURRENT_RELEASE_VERSION = "dev"` and do not prompt.
Release builds receive `AGENT_PLEASE_DAEMON_RELEASE_VERSION` from the tag in
`release-daemons.yml`; bump `VERSION` before tagging a new `daemon-v*` release.

`agent-please-daemon install` and `agent-please-daemon uninstall` are the
service entry points. macOS writes a LaunchAgent under
`~/Library/LaunchAgents`, Linux writes a system service under
`/etc/systemd/system`, and Windows creates an interactive non-elevated
`ONLOGON` scheduled task. The Linux service runs as the installing user, starts
at boot, and detects the user's Wayland session for desktop control when one is
available. Service definitions never contain auth tokens.

Daemon device names default to the operating system hostname. macOS uses
`SCDynamicStoreCopyLocalHostName` (with the configured computer name as
fallback), not the autogenerated `Unknown_...` value returned by `gethostname`.
Set a custom name with `--device-name "My Mac"` (or
`AGENT_PLEASE_DEVICE_NAME`) when running or installing the daemon; service
installation persists the custom name in the service definition, so rerun
`install` to change it. Signaling presence carries both the display name and
hostname. Client device lists use the custom name as the primary label and the
hostname as the secondary label; when no custom name is set, the hostname is
the primary label.

Daemon releases use `daemon-v<VERSION>` tags. The release workflow builds each
platform/architecture natively, signs and notarizes the macOS binaries with
Developer ID, and publishes checksummed artifacts. macOS binaries must never
be distributed without Developer ID signing and notarization. macOS uses the
`macos-latest` runner (Apple Silicon) and builds the installer in the same job
as the daemon so a release needs only one macOS runner. The macOS archive also
contains `Agent Please Daemon Status.app`, signed and ready for the updater.
The release workflow sets `AGENT_PLEASE_DAEMON_RELEASE_VERSION` from the tag,
so the running daemon can compare itself with `releases/latest`. Linux x86_64 uses
`ubuntu-latest`; the ARM jobs use the only native labels GitHub provides
(`ubuntu-24.04-arm` and `windows-11-arm`). Daemon releases are marked as the
repository's latest release; the iOS, Android, and macOS app release workflows
explicitly mark their releases `--latest=false`. This keeps
`releases/latest/download/...` pointed at daemon assets instead of whichever
app release was published most recently.

Platform tasks live in `mise/tasks/agent-please-<platform>-daemon.toml`, next
to the corresponding `macos-daemon/`, `linux-daemon/`, and `windows-daemon/`
project folders. Each platform has dedicated build, test, check, run, debug, and
production commands; its checks also validate `daemon-shared`. There is one
daemon per platform, not separate desktop and server products. Debug and
production commands:

```
mise run agent-please-macos-daemon-debug-install
mise run agent-please-linux-daemon-debug-install
mise run agent-please-windows-daemon-debug-install
```

Desktop capability is detected, not configured. For each task, Linux checks for
a Wayland session, the AT-SPI accessibility bus, and the XDG desktop portal.
macOS runs in the logged-in user's session and exposes computer-use tools because
the accessibility and screen-capture APIs are present. The first task that uses
them shows an Agent Please rationale dialog, then invokes the OS permission
prompt when the user continues. Permission is re-checked before each operation.
Windows checks UI Automation and a foreground window. If any required capability is absent,
the same daemon runs headlessly with shell, file, and network tools. The release
artifact is identical. Debug installs use `.daemon-debug/<platform>`, separate
device ids, separate credential entries, and separate service labels
(`*.debug`). Production uses the release channel and the public installer. Do
not point debug and production tasks at the same data directory or service.

The iOS, Android, and web `Devices` surfaces are the remote-control UI. They
connect to the authenticated signaling WebSocket as `controller`, filter
`presence` to online `desktop` daemons, and open a separate controller socket
for the selected device. `RemoteDeviceMachine` / `DevicesMachine` subscribe to
the daemon's journal with `agent.command` frames and list/load daemon-owned
conversations. Each conversation contains messages and task runs, so follow-up
turns continue the same transcript; task snapshots and activity remain available
as run detail. New daemons send `conversation_list`, `conversation_snapshot`,
`conversation_message`, and task events, while older daemons retain the legacy
task UI. This uses the daemon relay protocol directly; the legacy direct-WebRTC
RemoteAgent path is not the daemon transport.

`mise run agent-please-daemon-release` tags the current `VERSION` as
`daemon-v<VERSION>` and pushes the tag. The release workflow then builds and
publishes the platform artifacts; production install tasks install from those
GitHub releases. The release task refuses to run with uncommitted changes or a
reused tag.

Build and own the agent runtime rather than embedding Goose, Copilot SDK, or
an external agent engine. Narrow, maintained libraries are acceptable for
provider transport, MCP, persistence, and similar implementation details.
ACP may become an optional interoperability adapter later; it is not the
daemon's internal protocol or persistence contract.

## Settings information architecture

Keep Settings consistent across web, iOS, and Android. Group controls in this order: Account, Conversations and files, Devices and session, Support and legal, then Danger zone. Keep destructive account actions in the final Danger zone group and preserve confirmation. Share the hierarchy and actions, not the widgets: use native category rows and Back navigation on phones, and semantic links on the web. Avoid hiding categories in a picker or squeezing them into a tab bar.

## App Store privacy declarations

Apple's "collected" means data transmitted off the device in a way that we or a third-party partner can access for longer than necessary to service the request in real time. It does not mean only data stored in our own databases. Before changing App Store privacy answers, check provider-side caching and abuse-monitoring retention as well as our per-user Durable Object records. The current Google Cloud project has `DURABLE` Gemini caching; Google documents up to 24-hour cache retention and abuse-review retention for flagged prompts. AWS Bedrock is configured at account level in `us-east-1` with no data retention and model invocation logging disabled; AWS's `none` mode still permits retention of content flagged as potential CSAM. Also count the app's own session, command, pairing, billing, and connection records when they fall within Apple's data-type definitions.

## App updates

Native apps check for updates on cold start and present recommended-only, dismissible nudges. Android uses the Play In-App Updates flexible flow, including download progress and a restart action, and iOS uses the App Store lookup plus a native alert that opens the App Store product page. There is no blocking upgrade gate and no backend update-policy service. Keep `VERSION` aligned so the App Store comparison and Play version codes remain integers. The nudge state machine and UI live in `app/AppUpdateMachine.kt` / `app/AppUpdateNudge.kt` on Android and `App/AppUpdateMachine.swift` / `App/AppUpdateNudge.swift` on iOS. For UI validation, Android debug builds accept `-PagentPleaseForceUpdateVersion=<integer>` and iOS debug runs accept `SIMCTL_CHILD_AGENT_PLEASE_FORCE_UPDATE_VERSION=<integer>`; both are compiled out of release builds.

Android update nudges rely on Play In-App Updates. They are available only for a build installed from Google Play with the same application ID, signing key, and an account that owns the app; sideloaded/debug builds do not receive them. Use the official internal-app-sharing flow for deterministic testing, and treat the internal testing track as a Play-installed channel rather than a sideload. iOS App Store lookup only returns the public App Store version, so it cannot see TestFlight-only builds. TestFlight's own update mechanism is the supported path for that channel; do not put App Store Connect API credentials in the app to emulate it. The custom nudge therefore does not fire for a TestFlight-only release, and it will also be a no-op until the app has a public App Store listing. A future TestFlight nudge needs release metadata from our backend/release workflow, not a client-side App Store lookup.

`.github/workflows/checks.yml` gates pull requests and main with web, Durable Object, Android, Swift package, and iOS app checks. `.github/dependabot.yml` and `renovate.json` manage this repository's dependencies; Renovate auto-merges only after reported checks pass.

## Contextual permissions

**Request sensitive permissions just in time, with an explanation first (Hard Rule).** Never trigger local-network, push-notification, camera, microphone, photo-library, tracking, or similar permission prompts at app launch or while the user is doing something unrelated. Start the flow only after the user chooses the feature that needs it, show an in-app rationale that states what will happen and why, and invoke the system prompt only after the user confirms. If the OS has no explicit request API for a capability (for example local-network access), gate the first operation that triggers the system prompt behind that rationale. A denied permission must leave the rest of the app usable and offer a path to retry from the same contextual entry point. Permission lifecycle belongs in the owning state machine; the UI sends an event and renders the rationale, it does not perform the permission work itself. The machine owns permission waits, polling intervals, retry counts, and timeouts; actors perform a single wait or check and return an event, never the retry policy.

## Compact action buttons

**Prefer square icon buttons with a one-word label for frequent actions (Hard Preference).** Controls such as mute, camera, screen share, send, stop, and end should use a native button with a recognizable symbol and a short label, sized for a comfortable touch target, rather than a wide text-only button. Keep the accessible name and selected/destructive state explicit, use the platform's native control and styling, and preserve a text label when an icon alone would be ambiguous. Apply this to live-conversation, remote-control, and similar dense control surfaces when they are touched; do not replace a platform-native control with a custom lookalike. Use the platform's native icon set: SF Symbols on Apple, Material icons on Android, and the maintained Lucide Svelte package on web; do not hand-draw substitute SVG paths.

**Keep conversation actions anchored at the bottom (Hard Preference).** On a conversation detail or live-conversation surface, keep the primary actions (continue, mute, camera, screen share, send, end, delete) visible at the bottom within thumb reach. The transcript or history scrolls independently inside the remaining space; never place actions only after a long transcript. Use a safe-area-aware bottom container with a subtle separator, and keep the same arrangement on web, iOS, and Android.

**Expose a global mute control only while a conversation is active (Hard Preference).** When a live conversation continues while the user navigates elsewhere in the app, show a persistent floating mute/unmute control on non-live surfaces. Hide it on the live-conversation surface (where the primary controls already exist) and when no conversation is active; never show a disabled always-on microphone button. The control reflects the actual microphone mode and is a shortcut to the same state machine, not a second source of truth. On iOS, prefer the existing Live Activity/Dynamic Island for system-level control; on Android, the foreground-service media notification and MediaSession are the equivalent system surface. Web uses the Media Session API where the browser supports the video-conferencing actions. These system controls send the same machine events and mirror the same state; they never own an independent mute or conversation lifecycle.

**Return to the live UI for an ongoing conversation (Hard Rule).** A conversation-list or history entry whose id matches the active coordinator's conversation must open the live surface, not the saved-transcript detail. Mark that entry as ongoing. Opening a different conversation with Continue ends the previous live machine before starting the replacement. A child machine's initial `idle` snapshot is pre-start state, not evidence that the coordinator ended; only terminal `failed`/`ended` child states move the coordinator to its ended state. Cover the transient startup state and same-conversation reuse in coordinator tests on every platform.

## Billing and credits

Paid cloud usage is prepaid. The Store-listed native clients use their
first-party store billing: iOS and macOS use StoreKit 2, Android uses Google
Play Billing, and Windows uses Microsoft Store commerce for the
`$1`/`$5`/`$10`/`$100` consumable credit packs. The separately installed daemon
uses the authenticated web top-up flow. Native clients never grant credits:
they send the store transaction or purchase token to the Worker, which verifies
it, records the purchase idempotently, and updates the per-user wallet in the
Durable Object. The web app is read-only for balance and history.

`durable-object/src/routes/user/_components/billing/billingMachine.ts` is a
per-command state machine. Authentication, balance checks, product/ownership
validation, idempotency, refund eligibility, and result construction are states,
guards, and `assign` transitions; actors only perform SQL and store-network
I/O. Do not move that logic into helper classes. The `User` Durable Object runs
one billing machine per command and serializes them through `billingQueue` so
wallet updates cannot race. Per-conversation charges are authorized before
provider session creation and refunded when provider creation fails. Refund
notifications are hints; the machine re-verifies the store state before changing
the wallet.

`BILLING_PRODUCTS` defines the store product ids and credit amounts; the stores
use their nearest available price points. Starting or resuming a live
conversation costs `BILLING_CONVERSATION_CREDITS`; thinking, vision, and
decision operations are not billed separately. The public `/privacy` and
`/terms` pages must stay aligned with the billing data flow.

Home surfaces show the server-owned available balance next to the home heading
and link to billing. Native home billing machines load on first appearance and
refresh when the home surface resumes, so a purchase completed on the billing
screen is reflected without a manual restart.

## Voice feedback

Users can report bugs, request features, or give general feedback from a live conversation. The agent calls the `submit_feedback` tool with a kind, short title, and detailed description; the client opens a native/web confirmation form, submits `feedback.submitted` through the authenticated user transition, and returns the tool response to the provider. The Worker creates the GitHub issue server-side through GitHub's hosted MCP server (`issue_write` in the issues toolset) with a GitHub App installation token scoped to Issues write on the configured repository and returns `issueNumber`/`issueUrl`; clients never see the credential. Each submission gets a random support reference that appears in the public issue and in structured server logs alongside the user id, issue number, and kind; the public issue never includes the raw user id. `GITHUB_ISSUE_REPOSITORY` defaults to the public `agent-please/agent-please` repository, so every confirmation surface must warn users not to include sensitive information. `feedbackTool.ts` is the shared live-agent tool declaration (`submit_feedback`) consumed by Vertex and Azure session setup and mirrored by the native/AWS client transports. Clients confirm the kind and collected text before submitting. The form is also available from the live controls when the agent does not call the tool.

## Local-first orchestration and web search

**Local-first orchestration and tool execution (Hard Preference).** Keep task
orchestration, state, correlation, cancellation, result processing, and tool
execution on the user's device whenever practical. Remote models remain the
default for reasoning and speech because they are currently stronger than local
models; remote inference does not imply remote orchestration or tool execution.
When the current device cannot perform a tool call—for example because of
browser CORS or sandbox limits, or a mobile OS capability gap—delegate it to a
capable enrolled device, normally the user's desktop, over direct device
transport. Reach for a remote machine only when local execution is impossible
or impractical, and use the Durable Object only for identity, enrollment, and
signaling. Server-side calls remain appropriate for trusted service operations
that require server-held credentials, such as feedback, billing, and session
setup.

**Voice remains conversational while tools run (Target Architecture).** Model
tool calls as asynchronous tasks with explicit states, correlation IDs,
timeouts, cancellation, and stale-result protection. The voice model handles
audio and short acknowledgements while tasks execute; it processes simple
results and delegates multi-step work to the thinking model or orchestrator.
Provider adapters must preserve this behavior even when the realtime protocol
requires a tool response before the next model generation. Stop must cancel the
task and its child operations, not only audio.

Current native `web_search` executes asynchronously on-device, but the live
voice path still returns the completed result directly to the provider; the
general task orchestrator and live-voice delegation to an enrolled desktop are
not yet implemented.

### Device-side web search

**On-device web retrieval (Hard Preference).** Execute actions the agent
performs on the user's behalf—web search, browsing, and other tool execution—on
the user's device whenever practical. Outbound requests then originate from the
user's network and appear to providers as ordinary user traffic, avoiding a
central API-key chokepoint, service-wide rate limits, and per-query API cost.
Models that need GPUs may run remotely, including HTML or screenshot parsing
models, but web retrieval and the actions the agent performs stay on the
device. Do not proxy user web searches through our Worker or execute
model-written scripts.

The `web_search` function tool is declared in `searchTool.ts`, included in Vertex and Azure session setup, and mirrored by the native/AWS client transports. The model only sees the provider-neutral `web_search(query)` contract; search execution is independent of the model provider. Browser clients respond that search is unavailable because browser CORS cannot call search engines directly.

The native `SearchMachine` implementations use WKWebView on iOS and Android WebView for retrieval, with engine-specific DOM selectors behind the same tool contract. They try Bing, DuckDuckGo, Google, and Brave in order, detect challenge/CAPTCHA pages, and return compact title/URL/snippet records. If every engine fails, the live screen offers an "Open search in browser" fallback instead of pretending the search succeeded. `RUN_LIVE_SEARCH_TEST=1` runs the live search tests; the normal suites use fixtures.

A real browser engine is required for keyless retrieval because it executes JavaScript and retains normal browser state. DOM extraction is the primary input because it preserves links and structure; screenshots with OCR or vision models are fallbacks when DOM is unavailable. Any model-assisted extraction uses the existing fast language model (Ergo); do not introduce a separate extraction-model category, provider, or model-selection surface for this simple task. A WebView is not a guarantee: search engines can still challenge automated clients or change their markup, so engine selectors need regression coverage and live validation.

Keyed search APIs are not the default architecture. They centralize quota and
abuse risk and require either an embedded secret or a server-side proxy. If a
user supplies their own search-provider key, store it in platform credential
storage and call the provider directly from the device.

Provider-native search does not currently satisfy both requirements: Google Search grounding retains derived context for up to three days, AWS Bedrock Web Search does not fit the current live path or have unconditional ZDR, and Azure/Bing grounding leaves the Azure compliance boundary. Google Web Grounding for Enterprise is the only reviewed zero-retention cloud option, but it is cloud-side and conflicts with function tools such as feedback.

## Local Validation First

Run the owning app's mise tasks locally before pushing and use those results as the validation gate. Do not wait for GitHub Actions or release workflows to finish before continuing with other work; CI is a backstop, not the primary test loop. Inspect CI only when the operator asks or a failure is reported. Post-push Flux reconciliation and production health checks remain required and are not CI-waiting. See the **Local Browser Validation Before Push** rule in the parent repository for UI flows.

SOPS signing assets use the repository age recipient in `.sops.yaml`. Restore the private key with `mise run agent-please-signing-key-restore`; the task reads it from the cluster repository's Ansible vault. Restore the Android upload keystore and App Store Connect key with their platform signing tasks. For the local mise age secrets, run `mise run agent-please-machine-identity-restore` once to copy the SSH identity from the cluster checkout; it is the decryption recipient for those values.

## State machines and XState

XState v6 is beta as of 2026-12; the latest stable line is 5.33.x. Stay on
stable v5 until v6 is stable. Our model matches XState's core guidance: behavior
lives in states, supporting data lives in context, and work runs in effects or
actors. v6's transition functions also keep decisions, context patches, and
effects together.

The "no helper functions" and "thin actors" rules are project conventions,
not statechart requirements. XState permits named guards/actions and stateful
child actors. Use child machines for independent lifecycles; simple request
actors can remain thin I/O. v6 adds `actor.ask`/`enq.reply`, rejection events,
invariants/ensures, stricter configuration validation, and persistence changes.
Re-evaluate those features at stable; our `setup`/`provide`/`invoke` and
object-target usage should migrate cleanly.

Machine types live in `setup({ types: ... })`: context, input, events, and
actor contracts are declared there, and `SnapshotFrom`, `EventFromLogic`, and
`ActorRefFrom` derive from the machine. Do not maintain parallel context/event
aliases. One all-encompassing machine owns each lifecycle and its active
resources; components share that actor and send events instead of consulting
an independent resolver, singleton, cache, or wrapper. Keep actor bodies
inline in `setup({ actors })` unless a reusable pure calculation warrants its
own tests.

Swift lifecycle state machines are `actor`s, not shared mutable classes. The
actor owns the lifecycle state and its active resources and installs every
snapshot; its event entry point calls a synchronous pure transition kernel and
commits before any `await`. Effects run outside the pure transition and send
completion/failure back as events, never by mutating state directly. SwiftUI
observes the actor or a thin `@MainActor` adapter that mirrors snapshots for
rendering only. The same actor model applies to Kotlin and Rust effect/actor
types.

## TypeScript

The SvelteKit apps stay on TypeScript 6 until TypeScript 7.1 is stable. SvelteKit 3.5+ supports TypeScript 7.1+ for sync, and svelte-check 4.8.0 supports its content-mapper mode; TypeScript 7.0.2 does not provide the compiler API SvelteKit needs. The Durable Object has no SvelteKit dependency and uses TypeScript 7 directly.

`web/tsconfig.json` must keep `"extends": "$app/tsconfig"`. SvelteKit generates that configuration at `node_modules/$app/tsconfig.json` during `svelte-kit sync` and validates the exact module id. A VS Code `File '$app/tsconfig' not found` diagnostic is stale or appears before sync has run; run `mise run agent-please-web-checks` or `npx svelte-kit sync`, then refresh the file or TypeScript server. Do not replace it with a relative path, which makes SvelteKit warn.

When this repository is used as the cluster's submodule, the parent `mise.toml` supplies provider credentials and daemon environment. In a standalone checkout, provide those values through the environment or an untracked `mise.local.toml`; do not copy plaintext secrets into the repository.

## Public product narrative

The web app at `https://agentp.lease` is both the product and the canonical public product and download site. Keep the signed-out homepage product-first: lead with the live App Store and Google Play apps, then offer the web app as the browser alternative. The investor overview remains an unlisted, `noindex,follow` direct-share route, not a homepage, navigation, or sitemap destination. Every user-facing feature or platform change must update the relevant landing pages, capability documentation, search/social metadata, the repository `README.md`, and the organization profile README in `agent-please/.github` in the same change. This applies when the feature ships in a native client as well as in the web app. The GitHub READMEs are public product surfaces: keep their capability status, platform availability, current focus, and imagery aligned with the shipped implementation rather than treating them as developer-only afterthoughts. GitHub's org avatar, GitHub App logo, and repository social preview are part of the same public surface; keep them on the approved brand assets.

**Every feature gets a face (Hard Rule).** Every new feature ships with feature-specific Agent P imagery in the same change: at least one transparent 3D pose that expresses the user-facing outcome, plus a short motion/animation study when motion helps explain the state or story. Backend-only features get outcome art too; illustrate what the person gains, not the implementation internals. Treat this as part of the definition of done alongside the landing-page, capability, and metadata updates, not as a follow-up.

Use Nano Banana 3 for stills and Omni 1.2 Flash for motion studies. Record prompts and provenance in `brand/explorations/`, export optimized assets to the consuming apps, and wire them into the relevant product and marketing surfaces. Do not reuse generic Agent P art when a feature-specific scene would give the addition more personality and depth.

Keep claims precise: distinguish available behavior from product principles and roadmap work, and never present an unshipped capability as live. A feature is not fully documented until a visitor and a search engine can discover what changed without signing in.

**Privacy and analytics claims (Hard Rule).** Do not add third-party product
or marketing analytics SDKs or use user activity for advertising profiles.
Operational telemetry is first-party and limited to security, abuse
prevention, purchase verification, and service reliability.

**TODO: Zero-data-retention provider migration.** Migrate every production
provider path to a verified zero-data-retention configuration; do not claim the
policy publicly until all are complete. The inline TODO lives in
`durable-object/src/routes/user/_components/live/providerSelectionMachine.ts`.

## Direct device transport

Use WebRTC for direct mobile-to-desktop control first. It provides the NAT
traversal, encrypted peer connection, data channels, and media tracks without a
custom transport. The Durable Object is limited to identity, enrollment, and
batched signaling; prompts, tool calls, screen media, and audio stay direct
between devices. Keep the existing newline-delimited control protocol over a
reliable ordered data channel until the WebRTC path is validated end to end.
The Apple clients currently use a loopback TCP pipe so the existing client and
server machines remain unchanged while WebRTC carries the direct control
channel. That loopback pipe is migration scaffolding only; the target daemon
has no local IPC dependency. Durable Object signaling is implemented for the
Apple clients: an authenticated per-user WebSocket carries presence and SDP
offer/answer messages between the desktop and controller, while prompts, tool
calls, and media stay on the peer connection. The daemon's initial control
transport instead uses the authenticated relay for the smallest
cross-platform implementation; it must not be described as direct WebRTC until
that transport is implemented. Stateful socket wrappers are child
machines, not resource objects with their own lifecycle state.

Remote task lifetime is independent of transport lifetime. Losing WebRTC,
signaling, or voice connectivity must never stop a desktop task; only an
explicit authenticated stop command may do so. Reconnect and resubscribe to the
current task state. Treat stop as a request until the desktop acknowledges it,
and never imply that a stop succeeded while the transport is unavailable.

Revisit WireGuard only if WebRTC cannot meet a concrete requirement. If that
fallback is needed, use UniFFI or an equivalent maintained binding generator
that produces compile-time-typed Swift and Kotlin APIs from an IDL/schema.
Generated bindings must preserve argument, return, event, and error types; do
not hand-write an untyped C/JNI boundary, use runtime reflection, or dynamically
invoke functions. The C ABI may exist only as an implementation detail beneath
the generated bindings.

## Desktop authentication

Desktop clients use system-browser passkey authentication rather than embedded
webviews or native WebAuthn for the first release. The app opens
`/desktop/sign-in` with PKCE and an exact custom-scheme or loopback redirect,
the browser reuses its existing session or completes the passkey ceremony, and
the backend returns a short-lived, single-use handoff code. The app exchanges
that code for its own bearer session. Never place session tokens in callback
URLs or read browser cookies.

The handoff is bound to state, PKCE, the redirect URI, and the authenticated
session. Native clients store their session in Keychain, Windows Credential
Manager, or Secret Service. Keep browser-based sign-in as the common fallback;
native platform passkeys can be added later without changing the account model.

## Desktop updates

Desktop clients provide a user-initiated, in-app update flow: check, download,
verify, and launch or install the update without sending the user to a website.
Updates are not silent. Platform authorization prompts, such as UAC, macOS
administrator authorization, or polkit, are acceptable when the installation
location requires them. Never bypass operating-system security; verify the
publisher and signature before installing an update.
