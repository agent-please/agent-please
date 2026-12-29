# Agent Please Windows

Native Windows client built with Rust and Microsoft's WinUI Reactor
(`windows-reactor`). Reactor is a preview: pin its version, expect API changes,
and validate every upgrade against the Windows App Runtime version it targets.
The app owns its own state, storage, updater, and dependency versions; do not
share code with the Linux or Apple clients.

Read `../AGENTS.md` and `../../AGENTS.md` before changing the app. Read
`../brand/AGENTS.md` before changing product UI.

## Target architecture

The current combined app is a migration baseline. The target is a Store-listed
native Windows client with full web/mobile feature parity, plus a separately
installed Rust daemon for long-running local work. The daemon runs with the
signed-in user's authority, connects outbound to the remote control plane, and
has no local IPC dependency. It is not an NT service by default and does not
require logout survival. The Store app remains useful without it. Follow the
cross-platform daemon and distribution rules in `../AGENTS.md`.

## Source layout

Follow the same route/feature-folder convention as the other clients:

- `src/models/` is generated from `durable-object/openapi.yaml` by
  `mise run agent-please-rust-openapi-generate`. The task emits the full model
  surface and applies compiler fixes; do not hand-edit these files or maintain
  parallel API DTOs.
- `routes/app/app_screen.rs` is the Reactor composition root. It owns
  destination selection, authenticated feature creation, browser handoff, and
  maps machine effects onto `spawn_background` completion messages.
- `routes/home/home_dashboard_screen.rs` renders the signed-in dashboard and
  recent conversations. `routes/conversations/` owns the SQLite conversation
  store, transactional outbox, history machine, and transcript UI.
  `routes/billing/` owns the read-only wallet/history and browser top-up
  handoff. `routes/settings/` owns account editing, storage-location migration,
  handoff import/export, and confirmed deletion.
- `routes/auth/auth_machine.rs` owns the system-browser PKCE sign-in, session
  exchange, keyring persistence, and pure auth transitions. Its tests run on
  every host. Auth base URLs come from `AGENT_PLEASE_WEB_BASE_URL` and
  `AGENT_PLEASE_API_BASE_URL`, defaulting to the production services.
- `routes/computer_use/` owns the accessibility-first desktop-control runtime.
  `computer_use_machine.rs` is the portable observe/decide/act/verify state
  machine, decision client, and runtime; `windows_computer_use.rs` is the
  Windows-only UI Automation, SendInput, and screenshot actor. `vision.rs`
  creates a direct vision-session provider connection for accessibility-poor
  screens and parses screenshot actions. The live relay advertises
  `computer_use`, routes tool calls through the machine, and surfaces
  risky-action confirmations in the live UI. The native actor is compiled only
  on Windows, while the machine and runtime tests run on every host.
- `shared/transport.rs` reads the stored desktop session and performs generated
  user-transition requests. `shared/updates/update_machine.rs` owns the
  user-initiated update lifecycle, manifest verification, download, and
  installer handoff. Portable tests also run on non-Windows hosts.
- `main.rs` starts the Reactor application on Windows. `build.rs` stages the
  Windows App Runtime only on Windows.
- Colocate new unit tests with the code they exercise in a
  `#[cfg(test)] mod tests` module in the same file. Existing `*.test.rs` files
  migrate when their owning source file is touched.

Reactor and its runtime-staging dependency are target-specific
`[target.'cfg(target_os = "windows")'.dependencies]`, so rust-analyzer on macOS
or Linux analyzes only the portable modules instead of failing on Windows-only
crate source.

## Reactor and packaging

Use first-party WinUI 3 controls and keep UI state in the owning machine. Reactor
components are effect adapters, not a second state store.

The supported self-contained path is `windows-reactor-setup` from `build.rs`.
Distribute the executable together with the staged runtime DLLs and
subdirectories. Copying only the `.exe` is not a self-contained deployment. Do
not use `PublishSingleFile` guidance from .NET projects as evidence that Reactor
supports a zero-extraction single executable.

## Updates

Updates are user-initiated and built into the app. Download and verify the
signed installer, then launch it through Windows Installer; UAC prompts are
acceptable. Never bypass platform security or silently replace the running
application. Verify the manifest signature and artifact SHA-256 before launch.

A release build must set `AGENT_PLEASE_UPDATE_MANIFEST_URL` and
`AGENT_PLEASE_UPDATE_PUBLIC_KEY_HEX` at compile time. The private signing key
never enters the repository.

## Build and test

From the repository root on Windows:

- `mise run agent-please-windows-build`
- `mise run agent-please-windows-test`
- `mise run agent-please-windows-checks`
- `mise run agent-please-windows-run` (uses the local web and API services)

Use `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and
`cargo test` as the validation baseline. These portable checks run on any host.
The Reactor UI build and runtime staging require Windows; run
`agent-please-windows-build` or the full checks task on Windows before merging
UI changes.
