use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use agent_please_daemon_protocol::{
    CommandEnvelope, ControllerCommand, DaemonEvent, EventEnvelope, PROTOCOL_VERSION, TaskId,
    TaskSnapshot,
};
use agent_please_daemon_transport::{RelayConfiguration, RelayConnection, RelayEvent, connect};
use tokio::sync::{broadcast, mpsc};

use crate::agent_runtime::{
    AgentRuntime, RuntimeEvent, RuntimeEventSink, RuntimeRequest, RuntimeSession,
};
use crate::journal::SqliteTaskJournal;
use crate::task_machine::{TaskEffect, TaskEvent, TaskMachine};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DaemonError {
    pub message: String,
}

impl std::fmt::Display for DaemonError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for DaemonError {}

impl From<crate::journal::JournalError> for DaemonError {
    fn from(error: crate::journal::JournalError) -> Self {
        Self {
            message: error.message,
        }
    }
}

impl From<agent_please_daemon_transport::RelayError> for DaemonError {
    fn from(error: agent_please_daemon_transport::RelayError) -> Self {
        Self {
            message: error.message,
        }
    }
}

struct TaskRecord {
    snapshot: TaskSnapshot,
    runtime_session: Option<RuntimeSession>,
}

struct DaemonState {
    journal: SqliteTaskJournal,
    tasks: HashMap<TaskId, TaskRecord>,
}

struct DaemonCoreInner {
    runtime: Arc<dyn AgentRuntime>,
    state: Mutex<DaemonState>,
    events: broadcast::Sender<EventEnvelope>,
}

#[derive(Clone)]
pub struct DaemonCore {
    inner: Arc<DaemonCoreInner>,
}

impl DaemonCore {
    pub fn new(runtime: Arc<dyn AgentRuntime>, journal: SqliteTaskJournal) -> Self {
        let (events, _) = broadcast::channel(1024);
        Self {
            inner: Arc::new(DaemonCoreInner {
                runtime,
                state: Mutex::new(DaemonState {
                    journal,
                    tasks: HashMap::new(),
                }),
                events,
            }),
        }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<EventEnvelope> {
        self.inner.events.subscribe()
    }

    pub fn handle_command(
        &self,
        envelope: CommandEnvelope,
    ) -> Result<Vec<EventEnvelope>, DaemonError> {
        if envelope.version != PROTOCOL_VERSION {
            return Err(DaemonError {
                message: format!("unsupported protocol version {}", envelope.version),
            });
        }
        {
            let mut state = self.inner.state.lock().map_err(|_| DaemonError {
                message: "the daemon state lock is poisoned".to_string(),
            })?;
            if !state.journal.record_command_once(envelope.command_id)? {
                return Ok(Vec::new());
            }
        }
        match envelope.command {
            ControllerCommand::Subscribe { after_sequence } => {
                let state = self.inner.state.lock().map_err(|_| DaemonError {
                    message: "the daemon state lock is poisoned".to_string(),
                })?;
                Ok(state
                    .journal
                    .events_after(after_sequence.unwrap_or(0), 1000)?)
            }
            ControllerCommand::TaskStart { goal } => {
                let goal = goal.trim().to_string();
                if goal.is_empty() {
                    return Err(DaemonError {
                        message: "a task goal is required".to_string(),
                    });
                }
                let task_id = envelope.task_id.unwrap_or_default();
                self.start_task(task_id, goal)?;
                Ok(Vec::new())
            }
            ControllerCommand::TaskStop => {
                let task_id = envelope.task_id.ok_or_else(|| DaemonError {
                    message: "a task id is required to stop a task".to_string(),
                })?;
                self.stop_task(task_id)?;
                Ok(Vec::new())
            }
            ControllerCommand::Ping => {
                let mut state = self.inner.state.lock().map_err(|_| DaemonError {
                    message: "the daemon state lock is poisoned".to_string(),
                })?;
                let event =
                    Self::append_event(&mut state, &self.inner.events, None, DaemonEvent::Pong)?;
                Ok(vec![event])
            }
            ControllerCommand::TaskInput { .. } => Err(DaemonError {
                message: "task input is not implemented yet".to_string(),
            }),
            ControllerCommand::PermissionDecision { .. } => Err(DaemonError {
                message: "permission decisions are not implemented yet".to_string(),
            }),
        }
    }

    fn start_task(&self, task_id: TaskId, goal: String) -> Result<(), DaemonError> {
        let queued = TaskSnapshot::queued(task_id, goal);
        let preparing = {
            let mut state = self.inner.state.lock().map_err(|_| DaemonError {
                message: "the daemon state lock is poisoned".to_string(),
            })?;
            if state.tasks.contains_key(&task_id) {
                return Err(DaemonError {
                    message: "a task with this id already exists".to_string(),
                });
            }
            state.tasks.insert(
                task_id,
                TaskRecord {
                    snapshot: queued.clone(),
                    runtime_session: None,
                },
            );
            Self::append_event(
                &mut state,
                &self.inner.events,
                Some(task_id),
                DaemonEvent::TaskSnapshot(queued),
            )?;
            let transition =
                TaskMachine::transition(&state.tasks[&task_id].snapshot, TaskEvent::Start);
            state
                .tasks
                .get_mut(&task_id)
                .expect("task inserted")
                .snapshot = transition.snapshot.clone();
            Self::append_event(
                &mut state,
                &self.inner.events,
                Some(task_id),
                DaemonEvent::TaskSnapshot(transition.snapshot.clone()),
            )?;
            match transition.effects.first() {
                Some(TaskEffect::StartRuntime { goal, .. }) => RuntimeRequest {
                    task_id,
                    goal: goal.clone(),
                },
                _ => RuntimeRequest {
                    task_id,
                    goal: state.tasks[&task_id].snapshot.goal.clone(),
                },
            }
        };
        let inner = Arc::clone(&self.inner);
        let sink: RuntimeEventSink = Arc::new(move |event| {
            Self::handle_runtime_event(Arc::clone(&inner), task_id, event);
        });
        match self.inner.runtime.start(preparing, sink) {
            Ok(session) => {
                let mut state = self.inner.state.lock().map_err(|_| DaemonError {
                    message: "the daemon state lock is poisoned".to_string(),
                })?;
                if let Some(task) = state.tasks.get_mut(&task_id) {
                    task.runtime_session = Some(session);
                }
            }
            Err(error) => {
                Self::handle_runtime_event(
                    Arc::clone(&self.inner),
                    task_id,
                    RuntimeEvent::Failed {
                        message: error.message,
                    },
                );
            }
        }
        Ok(())
    }

    fn stop_task(&self, task_id: TaskId) -> Result<(), DaemonError> {
        let mut state = self.inner.state.lock().map_err(|_| DaemonError {
            message: "the daemon state lock is poisoned".to_string(),
        })?;
        let Some(task) = state.tasks.get_mut(&task_id) else {
            return Err(DaemonError {
                message: "the task does not exist".to_string(),
            });
        };
        let transition = TaskMachine::transition(&task.snapshot, TaskEvent::StopRequested);
        task.snapshot = transition.snapshot.clone();
        if let Some(session) = &task.runtime_session {
            session.request_stop();
        }
        Self::append_event(
            &mut state,
            &self.inner.events,
            Some(task_id),
            DaemonEvent::TaskSnapshot(transition.snapshot),
        )?;
        Ok(())
    }

    fn handle_runtime_event(inner: Arc<DaemonCoreInner>, task_id: TaskId, event: RuntimeEvent) {
        let mut state = match inner.state.lock() {
            Ok(state) => state,
            Err(_) => return,
        };
        let Some(task) = state.tasks.get_mut(&task_id) else {
            return;
        };
        if task.snapshot.is_terminal() {
            return;
        }
        match event {
            RuntimeEvent::Started {
                provider,
                tool_count,
            } => {
                let transition = TaskMachine::transition(
                    &task.snapshot,
                    TaskEvent::RuntimeStarted {
                        provider,
                        tool_count,
                    },
                );
                task.snapshot = transition.snapshot;
            }
            RuntimeEvent::Step { tool_count } => {
                let transition =
                    TaskMachine::transition(&task.snapshot, TaskEvent::RuntimeStep { tool_count });
                task.snapshot = transition.snapshot;
            }
            RuntimeEvent::ToolStarted {
                call_id,
                name,
                arguments,
            } => {
                let _ = Self::append_event(
                    &mut state,
                    &inner.events,
                    Some(task_id),
                    DaemonEvent::ToolStarted {
                        call_id,
                        name,
                        arguments,
                    },
                );
                return;
            }
            RuntimeEvent::ToolCompleted {
                call_id,
                name,
                output,
                is_error,
            } => {
                let _ = Self::append_event(
                    &mut state,
                    &inner.events,
                    Some(task_id),
                    DaemonEvent::ToolCompleted {
                        call_id,
                        name,
                        output,
                        is_error,
                    },
                );
                return;
            }
            RuntimeEvent::Output { text } => {
                let _ = Self::append_event(
                    &mut state,
                    &inner.events,
                    Some(task_id),
                    DaemonEvent::TaskOutput { text },
                );
                return;
            }
            RuntimeEvent::Completed { summary } => {
                let transition = TaskMachine::transition(
                    &task.snapshot,
                    TaskEvent::RuntimeCompleted {
                        summary: summary.clone(),
                    },
                );
                task.snapshot = transition.snapshot;
                task.runtime_session = None;
                let _ = Self::append_event(
                    &mut state,
                    &inner.events,
                    Some(task_id),
                    DaemonEvent::TaskCompleted { summary },
                );
            }
            RuntimeEvent::Failed { message } => {
                let transition = TaskMachine::transition(
                    &task.snapshot,
                    TaskEvent::RuntimeFailed {
                        message: message.clone(),
                    },
                );
                task.snapshot = transition.snapshot;
                task.runtime_session = None;
                let _ = Self::append_event(
                    &mut state,
                    &inner.events,
                    Some(task_id),
                    DaemonEvent::TaskFailed { message },
                );
            }
            RuntimeEvent::Stopped => {
                let transition = TaskMachine::transition(&task.snapshot, TaskEvent::RuntimeStopped);
                task.snapshot = transition.snapshot;
                task.runtime_session = None;
            }
        }
        let snapshot = state.tasks[&task_id].snapshot.clone();
        let _ = Self::append_event(
            &mut state,
            &inner.events,
            Some(task_id),
            DaemonEvent::TaskSnapshot(snapshot),
        );
    }

    fn append_event(
        state: &mut DaemonState,
        events: &broadcast::Sender<EventEnvelope>,
        task_id: Option<TaskId>,
        event: DaemonEvent,
    ) -> Result<EventEnvelope, DaemonError> {
        let envelope = state.journal.append(task_id, event)?;
        let _ = events.send(envelope.clone());
        Ok(envelope)
    }
}

pub struct DaemonNodeConfiguration {
    pub relay: RelayConfiguration,
    pub journal_path: PathBuf,
}

pub async fn run_desktop_daemon(
    configuration: DaemonNodeConfiguration,
    runtime: Arc<dyn AgentRuntime>,
) -> Result<(), DaemonError> {
    let journal = SqliteTaskJournal::open(configuration.journal_path)?;
    let core = DaemonCore::new(runtime, journal);
    let (relay_events, mut relay_events_receiver) = mpsc::channel(256);
    let relay = connect(configuration.relay, relay_events).await?;
    run_relay_loop(core, relay, &mut relay_events_receiver).await
}

async fn run_relay_loop(
    core: DaemonCore,
    relay: RelayConnection,
    relay_events: &mut mpsc::Receiver<RelayEvent>,
) -> Result<(), DaemonError> {
    let mut task_events = core.subscribe();
    loop {
        tokio::select! {
            relay_event = relay_events.recv() => {
                match relay_event {
                    Some(RelayEvent::Command { from, envelope }) => {
                        match core.handle_command(envelope) {
                            Ok(events) => {
                                for event in events {
                                    let _ = relay.send_event(Some(&from.id), event);
                                }
                            }
                            Err(error) => {
                                eprintln!("command failed: {}", error.message);
                            }
                        }
                    }
                    Some(RelayEvent::Disconnected { .. }) | None => break,
                    _ => {}
                }
            }
            task_event = task_events.recv() => {
                match task_event {
                    Ok(event) => {
                        let _ = relay.send_event(None, event);
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        }
    }
    relay.close().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use agent_please_daemon_protocol::{
        CommandEnvelope, ControllerCommand, DaemonEvent, TaskId, TaskSnapshot, TaskState,
    };

    use super::*;

    fn runtime() -> tokio::runtime::Runtime {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .unwrap()
    }

    #[test]
    fn daemon_runs_a_task_and_replays_its_journal() {
        runtime().block_on(async {
            let core = DaemonCore::new(
                Arc::new(crate::EchoAgentRuntime),
                SqliteTaskJournal::in_memory().unwrap(),
            );
            let mut events = core.subscribe();
            let task_id = TaskId::new();
            let command = CommandEnvelope::new(
                ControllerCommand::TaskStart {
                    goal: "write a test".to_string(),
                },
                Some(task_id),
            );
            core.handle_command(command.clone()).unwrap();
            core.handle_command(command).unwrap();

            let mut observed = Vec::new();
            tokio::time::timeout(Duration::from_secs(2), async {
                loop {
                    let event = events.recv().await.unwrap();
                    let finished = matches!(
                        &event.event,
                        DaemonEvent::TaskSnapshot(snapshot)
                            if snapshot.task_id == task_id
                                && snapshot.state == TaskState::Succeeded
                    );
                    observed.push(event);
                    if finished {
                        break;
                    }
                }
            })
            .await
            .unwrap();

            let replay = core
                .handle_command(CommandEnvelope::new(
                    ControllerCommand::Subscribe {
                        after_sequence: Some(0),
                    },
                    None,
                ))
                .unwrap();
            assert_eq!(replay.len(), observed.len());
            assert_eq!(
                replay
                    .iter()
                    .filter(|event| matches!(
                        event.event,
                        DaemonEvent::TaskSnapshot(TaskSnapshot {
                            state: TaskState::Preparing,
                            ..
                        })
                    ))
                    .count(),
                1
            );
        });
    }
}

#[cfg(test)]
mod remote_tests {
    use std::collections::HashMap;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    use agent_please_daemon_protocol::{
        CommandEnvelope, ControllerCommand, DaemonEvent, TaskId, TaskState,
    };
    use agent_please_daemon_transport::{PeerRole, RelayConfiguration, RelayEvent, connect};
    use futures_util::{SinkExt, StreamExt};
    use tokio::net::TcpListener;
    use tokio::sync::{Notify, mpsc};
    use tokio_tungstenite::tungstenite::Message;

    use super::*;

    struct TestRelay {
        address: std::net::SocketAddr,
        peer_count: Arc<AtomicUsize>,
        peer_notify: Arc<Notify>,
    }

    impl TestRelay {
        async fn start() -> Self {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let peer_count = Arc::new(AtomicUsize::new(0));
            let peer_notify = Arc::new(Notify::new());
            let server_peer_count = Arc::clone(&peer_count);
            let server_peer_notify = Arc::clone(&peer_notify);
            tokio::spawn(async move {
                let peers = Arc::new(Mutex::new(
                    HashMap::<usize, mpsc::UnboundedSender<String>>::new(),
                ));
                let mut next_peer = 0_usize;
                loop {
                    let (stream, _) = listener.accept().await.unwrap();
                    let peer_id = next_peer;
                    next_peer += 1;
                    let peers = Arc::clone(&peers);
                    let connection_peer_count = Arc::clone(&server_peer_count);
                    let connection_peer_notify = Arc::clone(&server_peer_notify);
                    tokio::spawn(async move {
                        let socket = match tokio_tungstenite::accept_async(stream).await {
                            Ok(socket) => socket,
                            Err(_) => return,
                        };
                        let (mut writer, mut reader) = socket.split();
                        let (sender, mut receiver) = mpsc::unbounded_channel::<String>();
                        peers.lock().unwrap().insert(peer_id, sender);
                        connection_peer_count.fetch_add(1, Ordering::SeqCst);
                        connection_peer_notify.notify_waiters();
                        let write_task = tokio::spawn(async move {
                            while let Some(text) = receiver.recv().await {
                                if writer.send(Message::Text(text.into())).await.is_err() {
                                    break;
                                }
                            }
                        });
                        while let Some(Ok(message)) = reader.next().await {
                            let Message::Text(text) = message else {
                                continue;
                            };
                            let mut value: serde_json::Value = serde_json::from_str(&text).unwrap();
                            let role = match value.get("type").and_then(|kind| kind.as_str()) {
                                Some("agent.command") => "controller",
                                _ => "desktop",
                            };
                            value["from"] = serde_json::json!({
                                "id": "relay-peer",
                                "role": role,
                                "name": "Test Relay",
                            });
                            let text = value.to_string();
                            let recipients = peers
                                .lock()
                                .unwrap()
                                .iter()
                                .filter(|(id, _)| **id != peer_id)
                                .map(|(_, sender)| sender.clone())
                                .collect::<Vec<_>>();
                            for recipient in recipients {
                                let _ = recipient.send(text.clone());
                            }
                        }
                        peers.lock().unwrap().remove(&peer_id);
                        connection_peer_count.fetch_sub(1, Ordering::SeqCst);
                        write_task.abort();
                    });
                }
            });
            Self {
                address,
                peer_count,
                peer_notify,
            }
        }
    }

    #[test]
    fn daemon_and_controller_complete_a_remote_task() {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                let relay = TestRelay::start().await;
                let directory = tempfile::tempdir().unwrap();
                let base_url = format!("http://{}", relay.address);
                let daemon_configuration = DaemonNodeConfiguration {
                    relay: RelayConfiguration {
                        base_url: base_url.clone(),
                        user_id: "user-1".to_string(),
                        device_id: "desktop-1".to_string(),
                        device_name: "Test Mac".to_string(),
                        role: PeerRole::Desktop,
                        auth_token: "test-token".to_string(),
                    },
                    journal_path: directory.path().join("daemon.sqlite3"),
                };
                let daemon = tokio::spawn(async move {
                    run_desktop_daemon(daemon_configuration, Arc::new(crate::EchoAgentRuntime))
                        .await
                });

                let (events, mut controller_events) = mpsc::channel(64);
                let controller = connect(
                    RelayConfiguration {
                        base_url,
                        user_id: "user-1".to_string(),
                        device_id: "controller-1".to_string(),
                        device_name: "Test Controller".to_string(),
                        role: PeerRole::Controller,
                        auth_token: "test-token".to_string(),
                    },
                    events,
                )
                .await
                .unwrap();
                let task_id = TaskId::new();
                tokio::time::timeout(Duration::from_secs(2), async {
                    while relay.peer_count.load(Ordering::SeqCst) < 2 {
                        relay.peer_notify.notified().await;
                    }
                })
                .await
                .unwrap();
                controller
                    .send_command(
                        Some("desktop-1"),
                        CommandEnvelope::new(
                            ControllerCommand::TaskStart {
                                goal: "verify remote execution".to_string(),
                            },
                            Some(task_id),
                        ),
                    )
                    .unwrap();

                let completed = tokio::time::timeout(Duration::from_secs(3), async {
                    while let Some(event) = controller_events.recv().await {
                        if let RelayEvent::Event { envelope, .. } = event {
                            if envelope.task_id != Some(task_id) {
                                continue;
                            }
                            if let DaemonEvent::TaskSnapshot(snapshot) = envelope.event
                                && snapshot.state == TaskState::Succeeded
                            {
                                break;
                            }
                        }
                    }
                })
                .await;
                assert!(completed.is_ok(), "remote task did not complete");
                controller.close().await;
                daemon.abort();
            });
    }
}
