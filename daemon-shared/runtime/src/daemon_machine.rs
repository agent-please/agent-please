use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;

use agent_please_daemon_protocol::{
    CommandEnvelope, ControllerCommand, DaemonEvent, EventEnvelope, PROTOCOL_VERSION, TaskId,
    TaskSnapshot,
};
use agent_please_daemon_transport::RelayConfiguration;
use tokio::sync::{broadcast, mpsc, oneshot};

use crate::agent_runtime::{
    AgentRuntime, RuntimeEvent, RuntimeEventSink, RuntimeRequest, RuntimeSession,
};
use crate::conversation_machine::{
    ConversationEffect, ConversationMachine, ConversationRegistry, ConversationRuntimeInput,
    ConversationSendInput, ConversationStartInput,
};
use crate::journal::SqliteTaskJournal;
use crate::status::DaemonStatusTracker;
use crate::task_machine::{TaskEffect, TaskEvent, TaskMachine};
use crate::update_machine::{
    DaemonUpdater, NoopUpdater, spawn_update_checker, update_event_is_current,
};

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

impl From<String> for DaemonError {
    fn from(message: String) -> Self {
        Self { message }
    }
}

impl From<agent_please_daemon_transport::RelayError> for DaemonError {
    fn from(error: agent_please_daemon_transport::RelayError) -> Self {
        Self {
            message: error.message,
        }
    }
}

impl From<std::io::Error> for DaemonError {
    fn from(error: std::io::Error) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

enum DaemonEventInput {
    Recovered(TaskSnapshot),
    Command {
        envelope: CommandEnvelope,
        generated_task_id: TaskId,
        generated_message_id: String,
        now_ms: i64,
    },
    Runtime {
        task_id: TaskId,
        event: RuntimeEvent,
        generated_message_id: String,
        now_ms: i64,
    },
}

enum DaemonEffect {
    Persist(Option<TaskId>, DaemonEvent),
    PersistConversation {
        task_id: Option<TaskId>,
        conversation_id: agent_please_daemon_protocol::ConversationId,
        event: DaemonEvent,
    },
    Respond(DaemonEvent),
    Restore(TaskSnapshot),
    Replay(u64),
    Start(RuntimeRequest),
    Stop(TaskId),
    StopAll,
    InstallUpdate {
        tag: String,
    },
    Release(TaskId),
}

enum DaemonMessage {
    Command(
        CommandEnvelope,
        oneshot::Sender<Result<Vec<EventEnvelope>, DaemonError>>,
    ),
    Publish(
        DaemonEvent,
        oneshot::Sender<Result<EventEnvelope, DaemonError>>,
    ),
    ActiveTaskCount(oneshot::Sender<usize>),
    Runtime(
        TaskId,
        RuntimeEvent,
        Option<std::sync::mpsc::SyncSender<()>>,
    ),
}

#[derive(Clone)]
pub struct DaemonCore {
    mailbox: mpsc::UnboundedSender<DaemonMessage>,
    events: broadcast::Sender<EventEnvelope>,
}

impl DaemonCore {
    pub async fn new(
        runtime: Arc<dyn AgentRuntime>,
        journal: SqliteTaskJournal,
    ) -> Result<Self, DaemonError> {
        Self::with_updater(runtime, journal, Arc::new(NoopUpdater)).await
    }

    pub async fn with_updater(
        runtime: Arc<dyn AgentRuntime>,
        mut journal: SqliteTaskJournal,
        updater: Arc<dyn DaemonUpdater>,
    ) -> Result<Self, DaemonError> {
        let (mailbox, mut receiver) = mpsc::unbounded_channel();
        let runtime_mailbox = mailbox.downgrade();
        let (events, _) = broadcast::channel(1024);
        let published_events = events.clone();
        let actor_updater = Arc::clone(&updater);
        let (ready, readiness) = oneshot::channel();
        tokio::task::spawn_blocking(move || {
            let mut snapshots: HashMap<TaskId, TaskSnapshot> = HashMap::new();
            let mut conversations = match journal.events_after(0, u32::MAX) {
                Ok(events) => ConversationRegistry::from_events(&events),
                Err(error) => {
                    let _ = ready.send(Err(DaemonError::from(error)));
                    return;
                }
            };
            let mut sessions = HashMap::<TaskId, RuntimeSession>::new();
            let mut recovered = match journal.snapshots() {
                Ok(snapshots) => snapshots.into_iter(),
                Err(error) => {
                    let _ = ready.send(Err(DaemonError::from(error)));
                    return;
                }
            };
            let actor_thread = std::thread::current().id();
            let mut ready = Some(ready);
            loop {
                let (input, reply, runtime_acknowledgment) =
                    if let Some(snapshot) = recovered.next() {
                        (DaemonEventInput::Recovered(snapshot), None, None)
                    } else {
                        if let Some(ready) = ready.take()
                            && ready.send(Ok(())).is_err()
                        {
                            break;
                        }
                        match receiver.blocking_recv() {
                            Some(DaemonMessage::ActiveTaskCount(reply)) => {
                                let count = snapshots
                                    .values()
                                    .filter(|snapshot| !snapshot.is_terminal())
                                    .count();
                                let _ = reply.send(count);
                                continue;
                            }
                            Some(DaemonMessage::Publish(event, reply)) => {
                                let result = journal.append(None, event).map_err(DaemonError::from);
                                if let Ok(envelope) = &result {
                                    let _ = published_events.send(envelope.clone());
                                }
                                let _ = reply.send(result);
                                continue;
                            }
                            Some(DaemonMessage::Command(envelope, reply)) => (
                                DaemonEventInput::Command {
                                    envelope,
                                    generated_task_id: TaskId::new(),
                                    generated_message_id: uuid::Uuid::new_v4().to_string(),
                                    now_ms: jiff::Timestamp::now().as_millisecond(),
                                },
                                Some(reply),
                                None,
                            ),
                            Some(DaemonMessage::Runtime(task_id, event, acknowledgment)) => (
                                DaemonEventInput::Runtime {
                                    task_id,
                                    event,
                                    generated_message_id: uuid::Uuid::new_v4().to_string(),
                                    now_ms: jiff::Timestamp::now().as_millisecond(),
                                },
                                None,
                                acknowledgment,
                            ),
                            None => break,
                        }
                    };
                let result = (|| -> Result<Vec<EventEnvelope>, DaemonError> {
                    let command_id = match &input {
                        DaemonEventInput::Command { envelope, .. }
                            if envelope.version == PROTOCOL_VERSION =>
                        {
                            Some(envelope.command_id)
                        }
                        _ => None,
                    };
                    if let Some(command_id) = command_id
                        && !journal.record_command_once(command_id)?
                    {
                        return Ok(Vec::new());
                    }
                    let mut response = Vec::new();
                    for effect in DaemonMachine::transition(&snapshots, &conversations, input)? {
                        match effect {
                            DaemonEffect::Persist(task_id, event) => {
                                let conversation_id = task_id.and_then(|task_id| {
                                    conversations.conversation_for_task(task_id)
                                });
                                let envelope = journal.append_in_conversation(
                                    task_id,
                                    conversation_id,
                                    event,
                                )?;
                                conversations.apply(&envelope);
                                match &envelope.event {
                                    DaemonEvent::TaskSnapshot(snapshot) => {
                                        snapshots.insert(snapshot.task_id, snapshot.clone());
                                    }
                                    DaemonEvent::Pong => response.push(envelope.clone()),
                                    _ => {}
                                }
                                let _ = published_events.send(envelope);
                            }
                            DaemonEffect::PersistConversation {
                                task_id,
                                conversation_id,
                                event,
                            } => {
                                let envelope = journal.append_in_conversation(
                                    task_id,
                                    Some(conversation_id),
                                    event,
                                )?;
                                conversations.apply(&envelope);
                                if let DaemonEvent::TaskSnapshot(snapshot) = &envelope.event {
                                    snapshots.insert(snapshot.task_id, snapshot.clone());
                                }
                                let _ = published_events.send(envelope);
                            }
                            DaemonEffect::Respond(event) => {
                                response.push(EventEnvelope::new(0, None, event));
                            }
                            DaemonEffect::Restore(snapshot) => {
                                snapshots.insert(snapshot.task_id, snapshot);
                            }
                            DaemonEffect::Replay(cursor) => {
                                response.extend(
                                    journal.events_after(cursor, 1000)?.into_iter().filter(
                                        |envelope| update_event_is_current(&envelope.event),
                                    ),
                                );
                            }
                            DaemonEffect::Start(request) => {
                                let task_id = request.task_id;
                                let mailbox = runtime_mailbox.clone();
                                let sink: RuntimeEventSink = Arc::new(move |event| {
                                    if let Some(mailbox) = mailbox.upgrade() {
                                        if std::thread::current().id() == actor_thread {
                                            let _ = mailbox
                                                .send(DaemonMessage::Runtime(task_id, event, None));
                                        } else {
                                            let (acknowledgment, processed) =
                                                std::sync::mpsc::sync_channel(1);
                                            if mailbox
                                                .send(DaemonMessage::Runtime(
                                                    task_id,
                                                    event,
                                                    Some(acknowledgment),
                                                ))
                                                .is_ok()
                                            {
                                                drop(mailbox);
                                                let _ = processed.recv();
                                            }
                                        }
                                    }
                                });
                                match runtime.start(request, Arc::clone(&sink)) {
                                    Ok(session) => {
                                        sessions.insert(task_id, session);
                                    }
                                    Err(error) => sink(RuntimeEvent::Failed {
                                        message: error.message,
                                    }),
                                }
                            }
                            DaemonEffect::Stop(task_id) => {
                                if let Some(session) = sessions.get(&task_id) {
                                    session.request_stop();
                                }
                            }
                            DaemonEffect::StopAll => {
                                for session in sessions.values() {
                                    session.request_stop();
                                }
                            }
                            DaemonEffect::InstallUpdate { tag } => {
                                let event = match actor_updater.install_release(&tag) {
                                    Ok(()) => {
                                        actor_updater.restart();
                                        DaemonEvent::UpdateInstalled {
                                            version: tag.clone(),
                                        }
                                    }
                                    Err(message) => DaemonEvent::UpdateFailed {
                                        version: tag.clone(),
                                        message,
                                    },
                                };
                                let envelope = journal.append(None, event)?;
                                let _ = published_events.send(envelope);
                            }
                            DaemonEffect::Release(task_id) => {
                                sessions.remove(&task_id);
                            }
                        }
                    }
                    Ok(response)
                })();
                if let Some(reply) = reply {
                    let _ = reply.send(result);
                } else if let Err(error) = result {
                    if let Some(ready) = ready.take() {
                        let _ = ready.send(Err(error));
                        break;
                    }
                    eprintln!("daemon runtime event failed: {error}");
                }
                if let Some(acknowledgment) = runtime_acknowledgment {
                    let _ = acknowledgment.send(());
                }
            }
            for session in sessions.into_values() {
                session.request_stop();
            }
        });
        readiness.await.map_err(|_| DaemonError {
            message: "the daemon actor stopped during startup".to_string(),
        })??;
        Ok(Self { mailbox, events })
    }

    pub fn subscribe(&self) -> broadcast::Receiver<EventEnvelope> {
        self.events.subscribe()
    }

    pub async fn handle_command(
        &self,
        envelope: CommandEnvelope,
    ) -> Result<Vec<EventEnvelope>, DaemonError> {
        let (reply, response) = oneshot::channel();
        self.mailbox
            .send(DaemonMessage::Command(envelope, reply))
            .map_err(|_| DaemonError {
                message: "the daemon actor is not running".to_string(),
            })?;
        response.await.map_err(|_| DaemonError {
            message: "the daemon actor stopped before replying".to_string(),
        })?
    }

    pub async fn active_task_count(&self) -> Result<usize, DaemonError> {
        let (reply, response) = oneshot::channel();
        self.mailbox
            .send(DaemonMessage::ActiveTaskCount(reply))
            .map_err(|_| DaemonError {
                message: "the daemon actor is not running".to_string(),
            })?;
        response.await.map_err(|_| DaemonError {
            message: "the daemon actor stopped before replying".to_string(),
        })
    }

    pub async fn publish_external(&self, event: DaemonEvent) -> Result<EventEnvelope, DaemonError> {
        let (reply, response) = oneshot::channel();
        self.mailbox
            .send(DaemonMessage::Publish(event, reply))
            .map_err(|_| DaemonError {
                message: "the daemon actor is not running".to_string(),
            })?;
        response.await.map_err(|_| DaemonError {
            message: "the daemon actor stopped before replying".to_string(),
        })?
    }
}

struct DaemonMachine;

impl DaemonMachine {
    fn transition(
        snapshots: &HashMap<TaskId, TaskSnapshot>,
        conversations: &ConversationRegistry,
        input: DaemonEventInput,
    ) -> Result<Vec<DaemonEffect>, DaemonError> {
        let effects = match input {
            DaemonEventInput::Recovered(snapshot) if snapshot.is_terminal() => {
                vec![DaemonEffect::Restore(snapshot)]
            }
            DaemonEventInput::Recovered(snapshot) => {
                let task_id = Some(snapshot.task_id);
                let message = "the daemon restarted before the task completed".to_string();
                let transition = TaskMachine::transition(
                    &snapshot,
                    TaskEvent::RuntimeFailed {
                        message: message.clone(),
                    },
                );
                vec![
                    DaemonEffect::Persist(task_id, DaemonEvent::TaskFailed { message }),
                    DaemonEffect::Persist(task_id, DaemonEvent::TaskSnapshot(transition.snapshot)),
                ]
            }
            DaemonEventInput::Command { envelope, .. } if envelope.version != PROTOCOL_VERSION => {
                return Err(DaemonError {
                    message: format!("unsupported protocol version {}", envelope.version),
                });
            }
            DaemonEventInput::Command {
                envelope,
                generated_task_id,
                generated_message_id,
                now_ms,
            } => match envelope.command {
                ControllerCommand::Subscribe { after_sequence } => {
                    vec![DaemonEffect::Replay(after_sequence.unwrap_or(0))]
                }
                ControllerCommand::UpdateInstall { tag } => {
                    if tag
                        .strip_prefix("daemon-v")
                        .and_then(|version| version.parse::<u64>().ok())
                        .is_none()
                    {
                        return Err(DaemonError {
                            message: "the update release tag is invalid".to_string(),
                        });
                    }
                    vec![
                        DaemonEffect::Persist(
                            None,
                            DaemonEvent::UpdateInstalling {
                                version: tag.clone(),
                            },
                        ),
                        DaemonEffect::StopAll,
                        DaemonEffect::InstallUpdate { tag },
                    ]
                }
                ControllerCommand::Ping => vec![DaemonEffect::Persist(None, DaemonEvent::Pong)],
                ControllerCommand::ConversationStart {
                    conversation_id,
                    text,
                    title,
                } => conversation_result_effects(
                    ConversationMachine::start(ConversationStartInput {
                        registry: conversations,
                        snapshots,
                        conversation_id,
                        task_id: envelope.task_id.unwrap_or(generated_task_id),
                        text,
                        title,
                        message_id: generated_message_id,
                        now_ms,
                    }),
                    Some(conversation_id),
                ),
                ControllerCommand::ConversationSend {
                    conversation_id,
                    text,
                } => conversation_result_effects(
                    ConversationMachine::send(ConversationSendInput {
                        registry: conversations,
                        snapshots,
                        conversation_id,
                        task_id: envelope.task_id.unwrap_or(generated_task_id),
                        text,
                        message_id: generated_message_id,
                        now_ms,
                    }),
                    Some(conversation_id),
                ),
                ControllerCommand::ConversationList => {
                    map_conversation_effects(ConversationMachine::list(conversations, snapshots))
                }
                ControllerCommand::ConversationLoad { conversation_id } => {
                    map_conversation_effects(ConversationMachine::load(
                        conversations,
                        snapshots,
                        conversation_id,
                    ))
                }
                ControllerCommand::ConversationRename {
                    conversation_id,
                    title,
                } => conversation_result_effects(
                    ConversationMachine::rename(
                        conversations,
                        snapshots,
                        conversation_id,
                        title,
                        now_ms,
                    ),
                    Some(conversation_id),
                ),
                ControllerCommand::ConversationDelete { conversation_id } => {
                    conversation_result_effects(
                        ConversationMachine::delete(conversations, snapshots, conversation_id),
                        Some(conversation_id),
                    )
                }
                ControllerCommand::TaskStart { goal } => {
                    let goal = goal.trim();
                    if goal.is_empty() {
                        return Err(DaemonError {
                            message: "a task goal is required".to_string(),
                        });
                    }
                    let task_id = envelope.task_id.unwrap_or(generated_task_id);
                    if snapshots.contains_key(&task_id) {
                        return Err(DaemonError {
                            message: "a task with this id already exists".to_string(),
                        });
                    }
                    let queued = TaskSnapshot::queued(task_id, goal.to_string());
                    let transition = TaskMachine::transition(&queued, TaskEvent::Start);
                    let [TaskEffect::StartRuntime { goal, .. }] = transition.effects.as_slice()
                    else {
                        return Err(DaemonError {
                            message: "the queued task did not request a runtime".to_string(),
                        });
                    };
                    vec![
                        DaemonEffect::Persist(Some(task_id), DaemonEvent::TaskSnapshot(queued)),
                        DaemonEffect::Persist(
                            Some(task_id),
                            DaemonEvent::TaskSnapshot(transition.snapshot),
                        ),
                        DaemonEffect::Start(RuntimeRequest {
                            task_id,
                            goal: goal.clone(),
                        }),
                    ]
                }
                ControllerCommand::TaskStop => {
                    let task_id = envelope.task_id.ok_or_else(|| DaemonError {
                        message: "a task id is required to stop a task".to_string(),
                    })?;
                    let snapshot = snapshots.get(&task_id).ok_or_else(|| DaemonError {
                        message: "the task does not exist".to_string(),
                    })?;
                    let transition = TaskMachine::transition(snapshot, TaskEvent::StopRequested);
                    if let [TaskEffect::StopRuntime { .. }] = transition.effects.as_slice() {
                        vec![
                            DaemonEffect::Persist(
                                Some(task_id),
                                DaemonEvent::TaskSnapshot(transition.snapshot),
                            ),
                            DaemonEffect::Stop(task_id),
                        ]
                    } else {
                        Vec::new()
                    }
                }
                ControllerCommand::TaskInput { .. } => {
                    return Err(DaemonError {
                        message: "task input is not implemented yet".to_string(),
                    });
                }
                ControllerCommand::PermissionDecision { .. } => {
                    return Err(DaemonError {
                        message: "permission decisions are not implemented yet".to_string(),
                    });
                }
            },
            DaemonEventInput::Runtime {
                task_id,
                event,
                generated_message_id,
                now_ms,
            } => {
                let conversation_effect =
                    ConversationMachine::runtime_event(ConversationRuntimeInput {
                        registry: conversations,
                        task_id,
                        event: &event,
                        message_id: generated_message_id,
                        now_ms,
                    });
                let Some(snapshot) = snapshots
                    .get(&task_id)
                    .filter(|snapshot| !snapshot.is_terminal())
                else {
                    return Ok(Vec::new());
                };
                let (task_event, publication) = match event {
                    RuntimeEvent::Started {
                        provider,
                        tool_count,
                    } => (
                        TaskEvent::RuntimeStarted {
                            provider,
                            tool_count,
                        },
                        None,
                    ),
                    RuntimeEvent::Step { tool_count } => {
                        (TaskEvent::RuntimeStep { tool_count }, None)
                    }
                    RuntimeEvent::Completed { summary } => (
                        TaskEvent::RuntimeCompleted {
                            summary: summary.clone(),
                        },
                        Some(DaemonEvent::TaskCompleted { summary }),
                    ),
                    RuntimeEvent::Failed { message } => (
                        TaskEvent::RuntimeFailed {
                            message: message.clone(),
                        },
                        Some(DaemonEvent::TaskFailed { message }),
                    ),
                    RuntimeEvent::Stopped => (TaskEvent::RuntimeStopped, None),
                    RuntimeEvent::Output { text } => {
                        let mut effects = vec![DaemonEffect::Persist(
                            Some(task_id),
                            DaemonEvent::TaskOutput { text },
                        )];
                        effects.extend(map_conversation_effects(conversation_effect));
                        return Ok(effects);
                    }
                    RuntimeEvent::ToolStarted {
                        call_id,
                        name,
                        arguments,
                    } => {
                        return Ok(vec![DaemonEffect::Persist(
                            Some(task_id),
                            DaemonEvent::ToolStarted {
                                call_id,
                                name,
                                arguments,
                            },
                        )]);
                    }
                    RuntimeEvent::ToolCompleted {
                        call_id,
                        name,
                        output,
                        is_error,
                    } => {
                        return Ok(vec![DaemonEffect::Persist(
                            Some(task_id),
                            DaemonEvent::ToolCompleted {
                                call_id,
                                name,
                                output,
                                is_error,
                            },
                        )]);
                    }
                };
                let next = TaskMachine::transition(snapshot, task_event).snapshot;
                if &next == snapshot {
                    return Ok(Vec::new());
                }
                let mut effects = map_conversation_effects(conversation_effect);
                if let Some(publication) = publication {
                    effects.push(DaemonEffect::Persist(Some(task_id), publication));
                }
                if next.is_terminal() {
                    effects.push(DaemonEffect::Release(task_id));
                }
                effects.push(DaemonEffect::Persist(
                    Some(task_id),
                    DaemonEvent::TaskSnapshot(next),
                ));
                effects
            }
        };
        Ok(effects)
    }
}

fn conversation_result_effects(
    result: Result<Vec<ConversationEffect>, String>,
    conversation_id: Option<agent_please_daemon_protocol::ConversationId>,
) -> Vec<DaemonEffect> {
    match result {
        Ok(effects) => map_conversation_effects(effects),
        Err(message) => vec![DaemonEffect::Respond(DaemonEvent::ConversationError {
            conversation_id,
            message,
        })],
    }
}

fn map_conversation_effects(
    effects: impl IntoIterator<Item = ConversationEffect>,
) -> Vec<DaemonEffect> {
    effects
        .into_iter()
        .map(|effect| match effect {
            ConversationEffect::Persist {
                task_id,
                conversation_id,
                event,
            } => DaemonEffect::PersistConversation {
                task_id,
                conversation_id,
                event,
            },
            ConversationEffect::StartRuntime { task_id, goal } => {
                DaemonEffect::Start(RuntimeRequest { task_id, goal })
            }
            ConversationEffect::Respond(event) => DaemonEffect::Respond(event),
        })
        .collect()
}

pub struct DaemonNodeConfiguration {
    pub relay: RelayConfiguration,
    pub journal_path: PathBuf,
}

pub async fn run_desktop_daemon(
    configuration: DaemonNodeConfiguration,
    runtime: Arc<dyn AgentRuntime>,
) -> Result<(), DaemonError> {
    run_desktop_daemon_with_updater(configuration, runtime, Arc::new(NoopUpdater)).await
}

pub async fn run_desktop_daemon_with_updater(
    configuration: DaemonNodeConfiguration,
    runtime: Arc<dyn AgentRuntime>,
    updater: Arc<dyn DaemonUpdater>,
) -> Result<(), DaemonError> {
    let journal = SqliteTaskJournal::open(&configuration.journal_path)?;
    let core = DaemonCore::with_updater(runtime, journal, Arc::clone(&updater)).await?;
    let status = DaemonStatusTracker::new(
        configuration.relay.device_name.clone(),
        configuration.relay.device_hostname.clone(),
    );
    spawn_update_checker(core.clone(), Arc::clone(&updater), status.clone());
    let (reconnect_sender, reconnect_receiver) = mpsc::unbounded_channel();
    #[cfg(unix)]
    {
        let socket_path = configuration
            .journal_path
            .parent()
            .map(crate::local_control::socket_path)
            .unwrap_or_else(|| PathBuf::from("daemon.sock"));
        if let Err(error) = crate::local_control::start_local_control(
            socket_path,
            status.clone(),
            core.clone(),
            reconnect_sender,
        )
        .await
        {
            eprintln!("local status control is unavailable: {}", error.message);
        }
    }
    #[cfg(not(unix))]
    drop(reconnect_sender);
    crate::supervisor_machine::run_supervisor(configuration.relay, core, reconnect_receiver, status)
        .await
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

    #[tokio::test]
    async fn startup_marks_interrupted_tasks_as_failed() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("daemon.sqlite3");
        let task_id = TaskId::new();
        {
            let mut journal = SqliteTaskJournal::open(&path).unwrap();
            let mut snapshot = TaskSnapshot::queued(task_id, "Finish the report".to_string());
            snapshot.state = TaskState::Running;
            journal
                .append(Some(task_id), DaemonEvent::TaskSnapshot(snapshot))
                .unwrap();
        }
        let core = DaemonCore::new(
            Arc::new(crate::EchoAgentRuntime),
            SqliteTaskJournal::open(&path).unwrap(),
        )
        .await
        .unwrap();

        let replay = core
            .handle_command(CommandEnvelope::new(
                ControllerCommand::Subscribe {
                    after_sequence: Some(0),
                },
                None,
            ))
            .await
            .unwrap();
        assert!(replay.iter().any(|envelope| matches!(
            &envelope.event,
            DaemonEvent::TaskFailed { message }
                if message == "the daemon restarted before the task completed"
        )));
        let snapshot = replay
            .iter()
            .rev()
            .find_map(|envelope| match &envelope.event {
                DaemonEvent::TaskSnapshot(snapshot) => Some(snapshot),
                _ => None,
            })
            .unwrap();
        assert_eq!(snapshot.state, TaskState::Failed);
        assert!(snapshot.is_terminal());
    }

    #[tokio::test]
    async fn conversations_support_follow_up_turns_and_replay() {
        let core = DaemonCore::new(
            Arc::new(crate::EchoAgentRuntime),
            SqliteTaskJournal::in_memory().unwrap(),
        )
        .await
        .unwrap();
        let mut events = core.subscribe();
        let conversation_id = agent_please_daemon_protocol::ConversationId::new();
        let first_task_id = TaskId::new();

        core.handle_command(CommandEnvelope::new(
            ControllerCommand::ConversationStart {
                conversation_id,
                text: "Check the deployment".to_string(),
                title: None,
            },
            Some(first_task_id),
        ))
        .await
        .unwrap();
        wait_for_task(&mut events, first_task_id).await;

        let second_task_id = TaskId::new();
        core.handle_command(CommandEnvelope::new(
            ControllerCommand::ConversationSend {
                conversation_id,
                text: "What changed?".to_string(),
            },
            Some(second_task_id),
        ))
        .await
        .unwrap();
        wait_for_task(&mut events, second_task_id).await;

        let replay = core
            .handle_command(CommandEnvelope::new(
                ControllerCommand::Subscribe {
                    after_sequence: Some(0),
                },
                None,
            ))
            .await
            .unwrap();
        let messages = replay
            .iter()
            .filter_map(|envelope| match &envelope.event {
                DaemonEvent::ConversationMessage { message } => Some(message),
                _ => None,
            })
            .collect::<Vec<_>>();
        assert_eq!(
            messages
                .iter()
                .map(|message| (message.role, message.text.as_str()))
                .collect::<Vec<_>>(),
            vec![
                (
                    agent_please_daemon_protocol::ConversationMessageRole::User,
                    "Check the deployment"
                ),
                (
                    agent_please_daemon_protocol::ConversationMessageRole::Assistant,
                    "Echo: Check the deployment"
                ),
                (
                    agent_please_daemon_protocol::ConversationMessageRole::User,
                    "What changed?"
                ),
                (
                    agent_please_daemon_protocol::ConversationMessageRole::Assistant,
                    "Echo: What changed?"
                ),
            ]
        );

        let list = core
            .handle_command(CommandEnvelope::new(
                ControllerCommand::ConversationList,
                None,
            ))
            .await
            .unwrap();
        let summary = list
            .iter()
            .find_map(|envelope| match &envelope.event {
                DaemonEvent::ConversationList { conversations } => conversations.first(),
                _ => None,
            })
            .unwrap();
        assert_eq!(summary.conversation_id, conversation_id);
        assert_eq!(summary.message_count, 4);
        assert_eq!(summary.active_task_id, None);

        let loaded = core
            .handle_command(CommandEnvelope::new(
                ControllerCommand::ConversationLoad { conversation_id },
                None,
            ))
            .await
            .unwrap();
        let detail = loaded
            .iter()
            .find_map(|envelope| match &envelope.event {
                DaemonEvent::ConversationSnapshot { conversation } => Some(conversation),
                _ => None,
            })
            .unwrap();
        assert_eq!(detail.messages.len(), 4);
        assert_eq!(detail.tasks.len(), 2);
    }

    async fn wait_for_task(events: &mut broadcast::Receiver<EventEnvelope>, task_id: TaskId) {
        tokio::time::timeout(Duration::from_secs(2), async {
            while let Ok(envelope) = events.recv().await {
                if envelope.task_id == Some(task_id)
                    && matches!(
                        &envelope.event,
                        DaemonEvent::TaskSnapshot(snapshot)
                            if snapshot.state == TaskState::Succeeded
                    )
                {
                    break;
                }
            }
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn update_install_journals_progress_and_invokes_the_platform_updater() {
        use std::sync::Mutex;

        struct RecordingUpdater {
            installed_tags: Mutex<Vec<String>>,
            restart_count: Mutex<u32>,
        }

        impl DaemonUpdater for RecordingUpdater {
            fn check_latest_release(
                &self,
            ) -> Result<Option<crate::update_machine::DaemonRelease>, String> {
                Ok(None)
            }

            fn install_release(&self, tag: &str) -> Result<(), String> {
                self.installed_tags.lock().unwrap().push(tag.to_string());
                Ok(())
            }

            fn restart(&self) {
                *self.restart_count.lock().unwrap() += 1;
            }
        }

        let updater = Arc::new(RecordingUpdater {
            installed_tags: Mutex::new(Vec::new()),
            restart_count: Mutex::new(0),
        });
        let core = DaemonCore::with_updater(
            Arc::new(crate::EchoAgentRuntime),
            SqliteTaskJournal::in_memory().unwrap(),
            updater.clone(),
        )
        .await
        .unwrap();
        let mut events = core.subscribe();

        core.handle_command(CommandEnvelope::new(
            ControllerCommand::UpdateInstall {
                tag: "daemon-v78".to_string(),
            },
            None,
        ))
        .await
        .unwrap();

        let installing = events.recv().await.unwrap();
        assert!(matches!(
            &installing.event,
            DaemonEvent::UpdateInstalling { version } if version == "daemon-v78"
        ));
        let installed = events.recv().await.unwrap();
        assert!(matches!(
            &installed.event,
            DaemonEvent::UpdateInstalled { version } if version == "daemon-v78"
        ));
        assert_eq!(
            *updater.installed_tags.lock().unwrap(),
            vec!["daemon-v78".to_string()]
        );
        assert_eq!(*updater.restart_count.lock().unwrap(), 1);
    }

    #[tokio::test]
    async fn completion_during_runtime_start_releases_the_session() {
        use std::sync::atomic::AtomicBool;

        struct ImmediateRuntime(Arc<AtomicBool>);

        impl AgentRuntime for ImmediateRuntime {
            fn start(
                &self,
                _request: RuntimeRequest,
                sink: RuntimeEventSink,
            ) -> Result<RuntimeSession, crate::RuntimeStartError> {
                sink(RuntimeEvent::Completed {
                    summary: "done".to_string(),
                });
                sink(RuntimeEvent::Output {
                    text: "late output".to_string(),
                });
                Ok(RuntimeSession::new(Arc::clone(&self.0)))
            }
        }

        let stop_requested = Arc::new(AtomicBool::new(false));
        let core = DaemonCore::new(
            Arc::new(ImmediateRuntime(Arc::clone(&stop_requested))),
            SqliteTaskJournal::in_memory().unwrap(),
        )
        .await
        .unwrap();
        let task_id = TaskId::new();
        core.handle_command(CommandEnvelope::new(
            ControllerCommand::TaskStart {
                goal: "finish immediately".to_string(),
            },
            Some(task_id),
        ))
        .await
        .unwrap();
        let replay = core
            .handle_command(CommandEnvelope::new(
                ControllerCommand::Subscribe {
                    after_sequence: None,
                },
                None,
            ))
            .await
            .unwrap();
        assert!(
            matches!(replay.last().map(|envelope| &envelope.event), Some(DaemonEvent::TaskSnapshot(snapshot)) if snapshot.state == TaskState::Succeeded)
        );
        assert!(
            !replay
                .iter()
                .any(|envelope| matches!(envelope.event, DaemonEvent::TaskOutput { .. }))
        );
        assert_eq!(
            Arc::strong_count(&stop_requested),
            2,
            "only the test and the runtime should retain the stop signal"
        );
    }

    #[test]
    fn daemon_runs_a_task_and_replays_its_journal() {
        runtime().block_on(async {
            let core = DaemonCore::new(
                Arc::new(crate::EchoAgentRuntime),
                SqliteTaskJournal::in_memory().unwrap(),
            )
            .await
            .unwrap();
            let mut events = core.subscribe();
            let task_id = TaskId::new();
            let command = CommandEnvelope::new(
                ControllerCommand::TaskStart {
                    goal: "write a test".to_string(),
                },
                Some(task_id),
            );
            core.handle_command(command.clone()).await.unwrap();
            core.handle_command(command).await.unwrap();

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
                .await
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
    use tokio::sync::{Notify, broadcast, mpsc};
    use tokio_tungstenite::tungstenite::Message;

    use super::*;

    struct TestRelay {
        address: std::net::SocketAddr,
        connection_count: Arc<AtomicUsize>,
        connection_notify: Arc<Notify>,
        disconnect: broadcast::Sender<()>,
    }

    impl TestRelay {
        async fn start() -> Self {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let connection_count = Arc::new(AtomicUsize::new(0));
            let connection_notify = Arc::new(Notify::new());
            let (disconnect, _) = broadcast::channel(16);
            let server_connection_count = Arc::clone(&connection_count);
            let server_connection_notify = Arc::clone(&connection_notify);
            let server_disconnect = disconnect.clone();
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
                    let connection_count = Arc::clone(&server_connection_count);
                    let connection_notify = Arc::clone(&server_connection_notify);
                    let mut disconnect_receiver = server_disconnect.subscribe();
                    tokio::spawn(async move {
                        let socket = match tokio_tungstenite::accept_async(stream).await {
                            Ok(socket) => socket,
                            Err(_) => return,
                        };
                        let (mut writer, mut reader) = socket.split();
                        let (sender, mut receiver) = mpsc::unbounded_channel::<String>();
                        peers.lock().unwrap().insert(peer_id, sender);
                        connection_count.fetch_add(1, Ordering::SeqCst);
                        connection_notify.notify_waiters();
                        let write_task = tokio::spawn(async move {
                            loop {
                                tokio::select! {
                                    text = receiver.recv() => {
                                        let Some(text) = text else {
                                            break;
                                        };
                                        if writer.send(Message::Text(text.into())).await.is_err() {
                                            break;
                                        }
                                    }
                                    _ = disconnect_receiver.recv() => {
                                        let _ = writer.close().await;
                                        break;
                                    }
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
                        write_task.abort();
                    });
                }
            });
            Self {
                address,
                connection_count,
                connection_notify,
                disconnect,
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
                        device_hostname: "test-mac.local".to_string(),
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
                        device_hostname: "test-controller.local".to_string(),
                        role: PeerRole::Controller,
                        auth_token: "test-token".to_string(),
                    },
                    events,
                )
                .await
                .unwrap();
                let task_id = TaskId::new();
                tokio::time::timeout(Duration::from_secs(2), async {
                    while relay.connection_count.load(Ordering::SeqCst) < 2 {
                        relay.connection_notify.notified().await;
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

    #[test]
    fn daemon_reconnects_after_a_relay_disconnect() {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                let relay = TestRelay::start().await;
                let directory = tempfile::tempdir().unwrap();
                let daemon_configuration = DaemonNodeConfiguration {
                    relay: RelayConfiguration {
                        base_url: format!("http://{}", relay.address),
                        user_id: "user-1".to_string(),
                        device_id: "desktop-1".to_string(),
                        device_name: "Test Mac".to_string(),
                        device_hostname: "test-mac.local".to_string(),
                        role: PeerRole::Desktop,
                        auth_token: "test-token".to_string(),
                    },
                    journal_path: directory.path().join("daemon.sqlite3"),
                };
                let daemon = tokio::spawn(async move {
                    run_desktop_daemon(daemon_configuration, Arc::new(crate::EchoAgentRuntime))
                        .await
                });

                tokio::time::timeout(Duration::from_secs(2), async {
                    while relay.connection_count.load(Ordering::SeqCst) < 1 {
                        relay.connection_notify.notified().await;
                    }
                })
                .await
                .unwrap();
                relay.disconnect.send(()).unwrap();
                tokio::time::timeout(Duration::from_secs(5), async {
                    while relay.connection_count.load(Ordering::SeqCst) < 2 {
                        relay.connection_notify.notified().await;
                    }
                })
                .await
                .unwrap();

                daemon.abort();
            });
    }
}
