# Agent Please Daemon

Cross-platform, per-user agent daemon. The daemon is independently installed
from the Store clients and runs long-lived work with the signed-in user's full
OS authority. It is not a privileged service by default and does not add a
workspace or command sandbox.

## Workspace shape

- `protocol/` — versioned wire types shared by every daemon and controller.
- `runtime/` — platform-neutral task state machine, journal, and our own agent
  runtime. These are identical on every platform.
- `transport/` — authenticated remote control transport. Remote controllers use
  the authenticated WebSocket relay; the protocol is transport-independent so
  direct WebRTC can replace it without changing task state. The transport sends
  a WebSocket ping every 10 seconds and reconnects when a pong does not arrive
  before the next interval, which prevents sleep/network changes from leaving a
  half-open connection that looks healthy.
- `runtime/src/local_control.rs` — same-user local status/control for the macOS
  menu-bar companion. The Unix socket is mode 0600 and never carries auth
  tokens. It is explicitly modeled with server and per-connection state
  machines: transitions decide request validation, status queries, reconnect,
  update start, and responses; thin socket actors only perform I/O.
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
Keep command, recovery, and runtime-event decisions inline in the daemon
transition. A single mailbox actor owns the registry and runtime handles;
callbacks send events, and only the actor runs persistence and runtime effects.
Persist tool start before executing a side effect and tool completion before
acknowledging it to the model. On recovery, non-idempotent interrupted tools
are marked interrupted, never blindly rerun.

The daemon runs in the interactive user session so it can control that user's
desktop. macOS uses a LaunchAgent, Windows a logon-session process, and Linux
a system service that runs as the installing user. Desktop availability is
detected at runtime rather than configured as a separate product or install
variant.

The daemon connects outbound to the authenticated control plane. Clients attach
from any device and resume from a durable event cursor. A running task survives
client disconnects. Only one controller may issue commands for a task at a
time; additional clients may observe.

## Owned runtime

The target desktop approval flow is one explicit, revocable grant per device,
not a prompt for each routine click or keystroke. A valid grant allows routine
actions for authenticated user requests while the user is away. Native OS
permission prompts still apply. Credentials and biometrics are handled by the
user, and purchases still require separate confirmation. The runtime, not the
model, enforces these boundaries. The device grant authorizes routine actions
without a per-action prompt. Sensitive-action handoff is not wired up yet;
credentials, biometrics, and purchases must not be attempted autonomously until
it is.
Computer-use mode keeps file tools but does not expose or dispatch shell commands.

Run `agent-please-daemon login`, then `agent-please-daemon approve-remote-access`
locally before starting the daemon. The grant is bound to the account, device,
and API endpoint. `agent-please-daemon revoke-remote-access` and `logout`
invalidate it. Revocation blocks new runs and stops active runs at their next
effect boundary; it cannot undo an effect already in progress. Reapproval
requires restarting the daemon. Routine actions do not prompt for approval.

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

## Service registration

The platform crates own `agent-please-daemon install` and
`agent-please-daemon uninstall`. macOS writes a per-user LaunchAgent, Linux a
system service running as the installing user, and Windows an interactive
non-elevated `ONLOGON` scheduled task. Unit files never contain auth tokens.
The service starts the same daemon binary and reconnects through the supervisor
when the control connection drops. `AGENT_PLEASE_DAEMON_CHANNEL=debug|production`
selects separate data directories, credential entries, and service names. The
service definition passes `--<channel>` so restarts retain the channel.

Linux desktop capability is detected per task: the daemon finds a Wayland
session (including one that appears after the system service starts), sets the
session bus environment, and verifies the AT-SPI accessibility bus and XDG
desktop portal over D-Bus. macOS exposes computer-use tools in the logged-in
user's session and shows an Agent Please rationale before the OS permission
prompt when a task first needs Accessibility or Screen Recording; Windows checks
UI Automation and a foreground window. When the required APIs are present,
computer-use tools are exposed; otherwise the daemon
exposes only shell, file, and network tools. The same service and binary
therefore work on desktops and headless servers without a mode flag.

**The programming model is UI + statecharts (Hard Rule).** Non-UI behavior is
owned by interoperating state machines; UI renders snapshots and sends events.
In `ComputerUseMachine`, permission checks, rationale prompts, OS requests,
polling intervals, retry counts, and timeout outcomes are states, context,
events, and effects. Platform actors execute one effect and return an event;
they must not own loops, polling, counters, or lifecycle decisions. Pure
calculations are inlined in transitions or value types.

## Updates and validation

Updates are user-initiated. The UI warns that active work will stop, the daemon
persists its journal, installs the verified update, and restarts. The user
explicitly resumes work in the first version.

Run `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and
`cargo test` from this directory and from each `*-daemon/` sibling. Platform-
specific service and computer-use actors require their native OS for full
validation.
