# Agent Please Linux

Native Linux client built with Rust and egui/eframe. This app owns its own
state, storage, updater, and dependency versions. Do not share code with the
Windows or Apple clients; platform-specific behavior belongs here.

Read `../AGENTS.md` and `../../AGENTS.md` before changing the app. Read
`../brand/AGENTS.md` before changing product UI.

## Target architecture

The current combined app is a migration baseline and development/admin client.
The target is a separately installed Rust daemon for long-running local work,
with the shared web/mobile control surfaces used for monitoring. It runs with
the signed-in user's authority, connects outbound to the remote control plane,
and has no local IPC dependency. Use `systemd --user` for desktop sessions;
a system service is optional for headless servers that must run without an
interactive login. Follow the cross-platform daemon rules in `../AGENTS.md`.

## Source layout

Follow the same route/feature-folder convention as the other clients:

- `src/models/` is generated from `durable-object/openapi.yaml` by
  `mise run agent-please-rust-openapi-generate`. The task emits the full model
  surface and applies compiler fixes; do not hand-edit these files or maintain
  parallel API DTOs.
- `routes/app/app_screen.rs` is the eframe composition root. It owns destination
  selection, authenticated feature creation, and browser handoff. The
  `routes/conversations/` machine owns the local-first transcript projection and
  transactional outbox; `routes/billing/` owns read-only wallet/history and
  browser top-ups; `routes/settings/` owns account editing, storage-location
  migration, handoff import/export, and confirmed deletion.
- `routes/auth/auth_machine.rs` owns the system-browser sign-in lifecycle,
  PKCE, loopback callback, keyring-backed session, and effect actors.
- `routes/auth/auth_screen.rs` renders auth state and sends typed events. It
  does not own persistence, the browser callback, or session exchange.
- `routes/computer_use/` owns the accessibility-first desktop-control runtime.
  `computer_use_machine.rs` is the portable observe/decide/act/verify state
  machine, decision client, and runtime; `linux_computer_use.rs` is the
  Linux-only AT-SPI and XDG Desktop Portal actor. Input uses the RemoteDesktop
  portal and screenshots use the Screenshot portal; there is no X11/XTest
  fallback. `vision.rs` creates a direct vision-session provider connection for
  accessibility-poor screens. The live relay advertises `computer_use`, routes
  tool calls through the machine, and surfaces risky-action confirmations in
  the live UI. The native actor is compiled only on Linux, while the machine
  and runtime tests run on every host.
- `shared/transport.rs` reads the stored desktop session and performs generated
  user-transition requests. `shared/updates/update_machine.rs` owns the
  user-initiated update lifecycle, manifest verification, download, and
  platform installer handoff.
- `main.rs` composes the machines and their platform actors at the eframe entry
  point.
- Colocate new unit tests with the code they exercise in a
  `#[cfg(test)] mod tests` module in the same file. Existing `*.test.rs` files
  migrate when their owning source file is touched. Drive machines through
  their public event entry points with actor closures local to each test.

## State and persistence

All offline state lives under the user's `agent-please` data directory. The
canonical transactional store is `state.sqlite3`; files that do not belong in
SQLite live beside it in `blobs/`. `AGENT_PLEASE_DATA_DIR` overrides the data
root for development and portable installs. A sibling `agent-please/` directory
next to the executable is used when present.

Conversation records and their transactional outbox entries commit together in
`routes/conversations/conversation_machine.rs`. UI reads come from SQLite. The
network is never in the UI's write path. WAL sidecar files belong to the live
database; use SQLite's backup or `VACUUM INTO` for a consistent export.
The optional working-directory store writes `AgentPlease/conversations/` with
`metadata.json` and `conversation.jsonl`; handoff packages preserve the full
message contract, including `messageCount` and message `id`/`timestamp`.

Machines use the explicit `(state, event) -> (state, effects)` model. State and
events are Rust enums with payloads; transitions are pure and exhaustive.
Effect runners perform I/O and return completion events. Do not add ViewModels,
service locators, shared mutable stores, or helper modules beside the machines.

## Updates

Updates are user-initiated and built into the app. The update machine verifies an
Ed25519-signed manifest and the downloaded artifact's SHA-256 before replacing a
user-writable AppImage or handing a package to the platform. Never bypass
platform security or silently replace a running application.

A release build must set `AGENT_PLEASE_UPDATE_MANIFEST_URL` and
`AGENT_PLEASE_UPDATE_PUBLIC_KEY_HEX` at compile time. Without both, the update UI
reports that updates are not configured for the build. The private signing key
never enters the repository.

## Build and test

From the repository root:

- `mise run agent-please-linux-build`
- `mise run agent-please-linux-test`
- `mise run agent-please-linux-checks`
- `mise run agent-please-linux-run` (uses the local web and API services)

Use `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and
`cargo test` as the validation baseline. Keep `AGENT_PLEASE_DATA_DIR` pointed at
a temporary directory for local development so the production store is never
touched.
