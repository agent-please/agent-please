![Agent Please — Ask kindly. Get things done.](brand/logo/agent-please-social-preview.png)

# Agent Please

**Your personal agent, on your side.**

Agent Please is a private, cross-platform personal agent for live conversation, shared visual context, and everyday help. Talk naturally with Agent P, show it what you are seeing, and keep control of what happens next — without an advertising feed or a reusable password.

The native iOS and Android apps are live on the App Store and Google Play. The web app remains available when you want to start in a browser.

[**Download for iPhone and iPad**](https://apps.apple.com/us/app/agent-please/id6846977567) · [**Get it on Android**](https://play.google.com/store/apps/details?id=com.atmzaiinformationtechnologyltd.agentplease) · [Open Agent Please](https://agentp.lease) · [Capabilities](https://agentp.lease/capabilities) · [Privacy](https://agentp.lease/privacy) · [Support](https://agentp.lease/support)

## What Agent Please does

| Capability | Status | Where |
| --- | --- | --- |
| Passkeys instead of passwords, plus one-time QR/word device linking | Available | Web, iOS, Android |
| Native apps on the App Store and Google Play | Available | iPhone, iPad, Android |
| Full-duplex live voice with visible state, live transcripts, mute, and end controls | Available | Web, iOS, Android |
| Provider fallback across Vertex AI Gemini Live, Amazon Nova Sonic, and Azure GPT Live | Available | Web, iOS, Android |
| Local conversation history, continuation context, and deletion | Available | Web, iOS, Android |
| Camera and screen sharing for visual context | In preview | Web, iOS, Android |
| Device-side web search with sourced answers | In preview | iOS, Android |
| Voice bug reports, feature requests, and general feedback | Available | Web, iOS, Android |
| Account-name editing and complete account deletion | Available | Web, iOS, Android |
| Recommended native app updates | Available | iOS, Android |
| Prepaid credits with native store verification and read-only web history | In preview | Web, iOS, Android |
| Direct phone-to-desktop control over an encrypted WebRTC channel | In development | macOS, iOS first |
| Native macOS, Windows, and Linux desktop companions | In development | macOS, Windows, Linux |
| Independently installed long-running daemon with desktop and headless operation | In development | macOS, Linux, Windows |
| Remote daemon control from a browser or phone | In preview | Web, iOS, Android |

“In preview” means the implementation is being exercised before it is presented as generally available. “In development” means it is not yet a shipped capability; see the [capability pages](https://agentp.lease/capabilities) for the precise scope.

## Current focus

- **Make the desktop agent controllable from anywhere.** The phone is becoming a controller for the desktop agent: direct WebRTC carries control and media while the Durable Object handles identity, enrollment, and signaling. An explicit, acknowledged stop remains independent of transport lifetime.
- **Make visual context useful and bounded.** Camera frames and full-display sharing are user-started, visibly indicated, and stoppable. Agent P sees what you choose to share, not an always-on feed.
- **Keep provider choice real.** Live sessions can move between configured providers before assistant audio begins, and provider state is visible rather than hidden behind a spinner.
- **Bring the same product to every screen.** Web, iOS, and Android share the live-session contract; macOS, Windows, and Linux companions are being built natively rather than wrapped as browser shells.
- **Keep cloud usage prepaid and understandable.** Native store purchases are verified server-side before credits arrive; each new or resumed conversation costs one credit, authorized before the provider session and refunded if provider creation fails.

## Agent Please Daemon

Agent Please Daemon is a separate, optional install for long-running work on a
machine you leave signed in. It is not required by the Store apps, and it is not
a restricted helper sandbox: the daemon runs with the signed-in user's OS
permissions and is controlled through an authenticated remote channel. Use it
for headless servers or for desktop work that should continue while you are
away or disconnected. Once it is online, it appears in the Devices surface on
web, iOS, and Android, where you can start a conversation, follow its transcript,
and continue it with follow-up turns while the daemon runs the work.

On Apple Silicon Macs, download the signed and notarized
[Agent Please Daemon installer](https://agentp.lease/install/macos/download),
open the DMG, and click **Install** in the installer app. It signs you in with
your passkey, approves remote control for this Mac, registers the per-user
LaunchAgent, and adds an Agent Please status icon to the menu bar. No Terminal
commands are required. The menu shows connection state, hostname, active
tasks, and updates; use **Reconnect** if the daemon is online in the background
but not visible in Devices.

Terminal installation is also available:

```sh
curl -fsSL https://agentp.lease/install/macos | sh
curl -fsSL https://agentp.lease/install/linux | sh
```

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://agentp.lease/install/windows | iex"
```

The installers verify the release checksum, complete browser sign-in and local
remote-control approval, and register a macOS LaunchAgent, a Linux system
service, or a Windows logon task. The same daemon works on desktops and
headless servers: it detects a Wayland session for computer use when one is
available and otherwise runs with shell, file, and network tools.

If the menu-bar icon is hidden on macOS 26 or later, allow Agent Please Daemon
Status under **System Settings → Menu Bar**. The macOS installer also accepts
the existing terminal command; browser visits to the installer URL now land on
the install instructions, while `curl`/`irm` still receive the script.

For local development, `mise run
agent-please-macos-daemon-status-debug-run` builds and starts the debug daemon
and a separate **Agent Please Daemon Status Debug** app. It uses the debug
socket, localhost URLs, and no login item or update prompts, so it can run
alongside the production app. First-time setup uses `mise run
agent-please-macos-daemon-debug-install`; stop only the debug status app with
`mise run agent-please-macos-daemon-status-debug-stop`. Production installs
always come from the signed GitHub Release/DMG, never from the debug task.

The daemon uses the operating system hostname by default. To give it a custom
name, run `agent-please-daemon --device-name "Studio" install` and restart the
service. The device list shows the custom name first and the hostname beneath
it.
See [AGENTS.md](AGENTS.md#daemon-installation-and-service-registration) for
release and service details.

## How it fits together

- **Web:** SvelteKit, TypeScript, XState, and an installable PWA.
- **Backend:** a Worker and Durable Objects running on workerd, with WebAuthn/passkeys, device pairing, live-session routing, and GitHub issue creation through GitHub's hosted MCP server.
- **Native:** Swift/SwiftUI on iOS and macOS, Kotlin on Android, Rust on Windows (WinUI Reactor) and Linux (egui/eframe), plus a shared Apple WebRTC transport.
- **Direct device transport:** WebRTC for control and media. The Durable Object is limited to identity, enrollment, and batched signaling; prompts, tool calls, and media stay direct between devices.
- **Device-side web search:** iOS and Android load search engines in a real WebView and extract compact results on-device; no search API key, cloud search proxy, or model-written script runtime is involved.
- **Voice feedback:** the live agent calls `submit_feedback`; the user reviews the kind, title, and description, and the backend creates a public GitHub issue with a scoped GitHub App installation token. The credential never reaches the client.
- **State:** user-visible lifecycles are explicit state machines, with deterministic transitions and thin I/O actors. This is how connection, capture, playback, feedback, and remote-task state stay understandable.

## Privacy and boundaries

Passkeys replace reusable passwords, sessions use platform credential storage, and there is no advertising profile. There are no third-party product or marketing analytics SDKs logging user activity; operational telemetry is limited to security, abuse prevention, purchase verification, and service reliability. Transcripts are stored locally on the device that held the conversation; continuing sends a bounded recent transcript as context to a new session.

Live audio, visual frames, prompts, and continuation context are processed by the configured AI provider to deliver the conversation. Agent Please does not claim end-to-end encryption, and provider retention is governed by the provider contract and configuration. Feedback submitted through the voice agent becomes a **public GitHub issue** containing the feedback kind, title, description, platform, and app version; do not include sensitive information. See the [privacy policy](https://agentp.lease/privacy) for the full data map.

## Explore the source

The repository is public so you can inspect how Agent Please works, from passkey ceremonies and provider routing to native capture and remote-control state machines.

| Path | What to look at |
| --- | --- |
| `web/` | SvelteKit product, marketing site, and PWA |
| `durable-object/` | Worker, Durable Objects, OpenAPI contract, and backend tests |
| `ios/` | Native iOS app and feature package |
| `android/` | Native Android app |
| `macos-desktop/` | Native macOS app and feature package |
| `swift-shared-packages/` | Shared Swift packages for Apple apps |
| `windows-desktop/` | Native Windows app in Rust |
| `linux-desktop/` | Native Linux app in Rust |
| `macos-daemon/` | macOS per-user agent daemon |
| `windows-daemon/` | Windows per-user agent daemon |
| `linux-daemon/` | Linux per-user agent daemon |
| `daemon-shared/` | Platform-neutral daemon protocol, runtime, transport, and auth |
| `brand/` | Brand rules, tokens, source artwork, motion contracts, and generation provenance |
| `store/` | Store release automation, privacy declarations, and submission notes |

Agent Please is designed, built, and maintained by a single developer at ATMZ AI Information Technology Ltd. The source is available under MIT for transparency and learning, not as a community-developed project or an invitation to contribute. There is no contributor onboarding or pull-request workflow; product direction and implementation stay with the maintainer.

## Tell Agent P what you think

Use the feedback tool in a live conversation to report a bug, request a feature, or share general feedback. You review the kind, title, and description before it becomes a public GitHub issue, and the app gives you a support reference for follow-up.

For account or product help, visit [agentp.lease/support](https://agentp.lease/support). Security and privacy questions are covered in the [privacy policy](https://agentp.lease/privacy).

## License

[MIT](LICENSE) © ATMZ AI Information Technology Ltd.