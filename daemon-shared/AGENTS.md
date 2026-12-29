# Agent Please Daemon

Cross-platform, per-user agent daemon. The daemon is independently installed
from the Store clients and runs long-lived work with the signed-in user's full
OS authority. It is not a privileged service by default and does not add a
workspace or command sandbox.

## Workspace shape

- `protocol/` — versioned wire types shared by every daemon and controller.
- `runtime/` — platform-neutral task state machine, journal, and our own agent
  runtime. These are identical on every platform.
- `transport/` — authenticated remote control transport. There is no local IPC
  API between a UI and daemon. The initial transport is the authenticated
  WebSocket relay; the protocol is transport-independent so direct WebRTC can
  replace it without changing task state.
- `auth/` — platform-neutral browser sign-in and credential handling.

The platform binaries live in separate sibling projects: `macos-daemon/`,
`linux-daemon/`, and `windows-daemon/`. Service registration, OS permissions,
credentials, process handling, and computer-use actors belong in those
platform-specific crates, not here.

Share code only when it is platform-neutral and genuinely identical. Duplication
is preferable to a premature cross-platform abstraction. Avoid custom macros
and macro DSLs; use ordinary types, functions, and explicit state machines.
Target-specific dependencies and modules are acceptable, but do not scatter
platform logic through conditional compilation inside shared crates.

## Execution model

Every task has a pure transition function and a durable append-only journal.
Persist tool start before executing a side effect and tool completion before
acknowledging it to the model. On recovery, non-idempotent interrupted tools
are marked interrupted, never blindly rerun.

The daemon runs in the interactive user session so it can control that user's
desktop. macOS uses a LaunchAgent, Windows a logon-session process, and Linux
`systemd --user`. Surviving logout is optional; headless Linux servers may use
a system service.

The daemon connects outbound to the authenticated control plane. Clients attach
from any device and resume from a durable event cursor. A running task survives
client disconnects. Only one controller may issue commands for a task at a
time; additional clients may observe.

## Owned runtime

Do not embed Goose, Copilot SDK, or another agent engine. The runtime owns
provider adapters, streaming, tool calls, MCP, compaction, retries, and
credential refresh. Use narrow maintained libraries for protocol and
persistence details, not a third-party agent orchestrator.

## Time handling

Use [Jiff](https://docs.rs/jiff/latest/jiff/) for all new Rust date/time code.
Do not add Chrono. Migrate existing Chrono call sites when their owning file is
touched; the OpenAPI generator's Chrono output remains an isolated legacy
boundary until the generator can emit Jiff.

## Tests

Rust unit tests are colocated with the code they exercise in a
`#[cfg(test)] mod tests` module in the same file. Integration tests may remain
in `tests/` only when they exercise a public cross-crate contract. Do not create
parallel `*.test.rs` files for ordinary unit tests.

## Updates and validation

Updates are user-initiated. The UI warns that active work will stop, the daemon
persists its journal, installs the verified update, and restarts. The user
explicitly resumes work in the first version.

Run `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and
`cargo test` from this directory and from each `*-daemon/` sibling. Platform-
specific service and computer-use actors require their native OS for full
validation.
