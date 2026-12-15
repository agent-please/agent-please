![Agent Please — Ask kindly. Get things done.](brand/logo/agent-please-social-preview.png)

# Agent Please

**Your personal agent, on your side.**

Agent Please is a private, cross-platform personal agent for live conversation, shared visual context, and everyday help. Talk naturally with Agent P, show it what you are seeing, and keep control of what happens next — without an advertising feed or a reusable password.

[**Open Agent Please**](https://agentp.lease) · [Capabilities](https://agentp.lease/capabilities) · [Privacy](https://agentp.lease/privacy) · [Support](https://agentp.lease/support)

## What Agent Please does

| Capability | Status | Where |
| --- | --- | --- |
| Passkeys instead of passwords, plus one-time QR/word device linking | Available | Web, iOS, Android |
| Full-duplex live voice with visible state, live transcripts, mute, and end controls | Available | Web, iOS, Android |
| Provider fallback across Vertex AI Gemini Live, Amazon Nova Sonic, and Azure GPT Live | Available | Web, iOS, Android |
| Local conversation history, continuation context, and deletion | Available | Web, iOS, Android |
| Camera and screen sharing for visual context | In preview | Web, iOS, Android |
| Voice bug reports, feature requests, and general feedback | Available | Web, iOS, Android |
| Account-name editing and complete account deletion | Available | Web, iOS, Android |
| Recommended native app updates | Available | iOS, Android |
| Direct phone-to-desktop control over an encrypted WebRTC channel | In development | macOS, iOS first |
| Native macOS, Windows, and Linux desktop companions | In development | macOS, Windows, Linux |

“In preview” means the implementation is being exercised before it is presented as generally available. “In development” means it is not yet a shipped capability; see the [capability pages](https://agentp.lease/capabilities) for the precise scope.

## Current focus

- **Make the desktop agent controllable from anywhere.** The phone is becoming a controller for the desktop agent: direct WebRTC carries control and media while the Durable Object handles identity, enrollment, and signaling. An explicit, acknowledged stop remains independent of transport lifetime.
- **Make visual context useful and bounded.** Camera frames and full-display sharing are user-started, visibly indicated, and stoppable. Agent P sees what you choose to share, not an always-on feed.
- **Keep provider choice real.** Live sessions can move between configured providers before assistant audio begins, and provider state is visible rather than hidden behind a spinner.
- **Bring the same product to every screen.** Web, iOS, and Android share the live-session contract; macOS, Windows, and Linux companions are being built natively rather than wrapped as browser shells.

## How it fits together

- **Web:** SvelteKit, TypeScript, XState, and an installable PWA.
- **Backend:** a Worker and Durable Objects running on workerd, with WebAuthn/passkeys, device pairing, live-session routing, and GitHub issue creation through GitHub's hosted MCP server.
- **Native:** Swift/SwiftUI on iOS and macOS, Kotlin on Android, Rust on Windows (WinUI Reactor) and Linux (egui/eframe), plus a shared Apple WebRTC transport.
- **Direct device transport:** WebRTC for control and media. The Durable Object is limited to identity, enrollment, and batched signaling; prompts, tool calls, and media stay direct between devices.
- **Voice feedback:** the live agent calls `submit_feedback`; the user reviews the kind, title, and description, and the backend creates a public GitHub issue with a scoped GitHub App installation token. The credential never reaches the client.
- **State:** user-visible lifecycles are explicit state machines, with deterministic transitions and thin I/O actors. This is how connection, capture, playback, feedback, and remote-task state stay understandable.

## Privacy and boundaries

Passkeys replace reusable passwords, sessions use platform credential storage, and there is no advertising profile. Transcripts are stored locally on the device that held the conversation; continuing sends a bounded recent transcript as context to a new session.

Live audio, visual frames, prompts, and continuation context are processed by the configured AI provider to deliver the conversation. Agent Please does not claim end-to-end encryption, and provider retention is governed by the provider contract and configuration. Feedback submitted through the voice agent becomes a **public GitHub issue** containing the feedback kind, title, description, platform, and app version; do not include sensitive information. See the [privacy policy](https://agentp.lease/privacy) for the full data map.

## Repository layout

| Path | Purpose |
| --- | --- |
| `web/` | SvelteKit product, marketing site, and PWA |
| `durable-object/` | Worker, Durable Objects, OpenAPI contract, and backend tests |
| `ios/` | Native iOS app and feature package |
| `android/` | Native Android app |
| `macos/` | Native macOS app and feature package |
| `apple-transport/` | Shared Apple WebRTC transport package |
| `windows/` | Native Windows app in Rust |
| `linux/` | Native Linux app in Rust |
| `brand/` | Brand rules, tokens, source artwork, motion contracts, and generation provenance |
| `store/` | Store privacy declarations and submission notes |

## Develop and validate

Tool versions and recurring workflows are declared in `mise.toml` and `mise/tasks/`. Install the declared tools with `mise install`, then run the owning checks locally before opening a pull request:

```sh
mise run agent-please-web-checks
mise run agent-please-durable-object-checks
mise run agent-please-android-checks
mise run agent-please-ios-checks
mise run agent-please-macos-checks
mise run agent-please-apple-transport-test
mise run agent-please-windows-checks
mise run agent-please-linux-checks
```

Use the platform-specific run tasks to exercise the apps locally:

```sh
mise run agent-please-web-run
mise run agent-please-ios-app-run
mise run agent-please-macos-run
mise run agent-please-android-build
mise run agent-please-windows-run
mise run agent-please-linux-run
```

Read [AGENTS.md](AGENTS.md) before changing the repository and [brand/AGENTS.md](brand/AGENTS.md) before changing product UI or imagery. Every user-facing change must keep the marketing pages, capability documentation, and this README aligned.

## Feedback and support

Open an [issue](https://github.com/agent-please/agent-please/issues) for a bug, feature request, or general feedback. You can also submit feedback from a live conversation; the same public issue tracker is used either way.

For account or product help, visit [agentp.lease/support](https://agentp.lease/support). Security and privacy questions are covered in the [privacy policy](https://agentp.lease/privacy).

## License

[MIT](LICENSE) © ATMZ AI Information Technology Ltd.