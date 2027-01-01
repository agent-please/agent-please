use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

pub const PROTOCOL_VERSION: u16 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct CommandId(Uuid);

impl CommandId {
    pub fn new() -> Self {
        Self(Uuid::new_v4())
    }

    pub fn from_uuid(value: Uuid) -> Self {
        Self(value)
    }

    pub fn as_uuid(&self) -> Uuid {
        self.0
    }
}

impl Default for CommandId {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct TaskId(Uuid);

impl TaskId {
    pub fn new() -> Self {
        Self(Uuid::new_v4())
    }

    pub fn from_uuid(value: Uuid) -> Self {
        Self(value)
    }

    pub fn as_uuid(&self) -> Uuid {
        self.0
    }
}

impl Default for TaskId {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TaskState {
    Queued,
    Preparing,
    Running,
    Stopping,
    Stopped,
    Succeeded,
    Failed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskSnapshot {
    pub task_id: TaskId,
    pub goal: String,
    pub state: TaskState,
    pub provider: Option<String>,
    pub step_count: u32,
    pub tool_count: u32,
    pub message: Option<String>,
}

impl TaskSnapshot {
    pub fn queued(task_id: TaskId, goal: String) -> Self {
        Self {
            task_id,
            goal,
            state: TaskState::Queued,
            provider: None,
            step_count: 0,
            tool_count: 0,
            message: None,
        }
    }

    pub fn is_terminal(&self) -> bool {
        matches!(
            self.state,
            TaskState::Stopped | TaskState::Succeeded | TaskState::Failed
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ControllerCommand {
    Subscribe { after_sequence: Option<u64> },
    TaskStart { goal: String },
    TaskStop,
    TaskInput { text: String },
    PermissionDecision { request_id: String, approved: bool },
    UpdateInstall { tag: String },
    Ping,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CommandEnvelope {
    pub version: u16,
    pub command_id: CommandId,
    pub task_id: Option<TaskId>,
    pub issued_at_ms: i64,
    pub command: ControllerCommand,
}

impl CommandEnvelope {
    pub fn new(command: ControllerCommand, task_id: Option<TaskId>) -> Self {
        Self {
            version: PROTOCOL_VERSION,
            command_id: CommandId::new(),
            task_id,
            issued_at_ms: Timestamp::now().as_millisecond(),
            command,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DaemonEvent {
    TaskSnapshot(TaskSnapshot),
    TaskOutput {
        text: String,
    },
    TaskCompleted {
        summary: String,
    },
    TaskFailed {
        message: String,
    },
    TaskStopped,
    PermissionRequested {
        request_id: String,
        title: String,
        detail: String,
    },
    ToolStarted {
        call_id: String,
        name: String,
        arguments: serde_json::Value,
    },
    ToolCompleted {
        call_id: String,
        name: String,
        output: String,
        is_error: bool,
    },
    UpdateAvailable {
        version: String,
        tag: String,
        release_url: String,
    },
    UpdateInstalling {
        version: String,
    },
    UpdateInstalled {
        version: String,
    },
    UpdateFailed {
        version: String,
        message: String,
    },
    CommandRejected {
        command_id: CommandId,
        message: String,
    },
    Pong,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EventEnvelope {
    pub version: u16,
    pub sequence: u64,
    pub task_id: Option<TaskId>,
    pub occurred_at_ms: i64,
    pub event: DaemonEvent,
}

impl EventEnvelope {
    pub fn new(sequence: u64, task_id: Option<TaskId>, event: DaemonEvent) -> Self {
        Self {
            version: PROTOCOL_VERSION,
            sequence,
            task_id,
            occurred_at_ms: Timestamp::now().as_millisecond(),
            event,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WireMessage {
    Command(CommandEnvelope),
    Event(EventEnvelope),
}

pub fn encode_message(message: &WireMessage) -> Result<String, serde_json::Error> {
    serde_json::to_string(message)
}

pub fn decode_message(text: &str) -> Result<WireMessage, serde_json::Error> {
    serde_json::from_str(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_round_trips_with_version_and_task() {
        let task_id = TaskId::new();
        let message = WireMessage::Command(CommandEnvelope::new(
            ControllerCommand::TaskStart {
                goal: "Summarize the repository".to_string(),
            },
            Some(task_id),
        ));

        let decoded = decode_message(&encode_message(&message).unwrap()).unwrap();

        assert_eq!(decoded, message);
        let WireMessage::Command(command) = decoded else {
            panic!("expected command");
        };
        assert_eq!(command.version, PROTOCOL_VERSION);
        assert_eq!(command.task_id, Some(task_id));
    }

    #[test]
    fn update_command_and_events_round_trip() {
        let command = WireMessage::Command(CommandEnvelope::new(
            ControllerCommand::UpdateInstall {
                tag: "daemon-v78".to_string(),
            },
            None,
        ));
        assert_eq!(
            decode_message(&encode_message(&command).unwrap()).unwrap(),
            command
        );

        let events = [
            DaemonEvent::UpdateAvailable {
                version: "78".to_string(),
                tag: "daemon-v78".to_string(),
                release_url: "https://example.com/releases/daemon-v78".to_string(),
            },
            DaemonEvent::UpdateInstalling {
                version: "daemon-v78".to_string(),
            },
            DaemonEvent::UpdateInstalled {
                version: "daemon-v78".to_string(),
            },
            DaemonEvent::UpdateFailed {
                version: "daemon-v78".to_string(),
                message: "Checksum verification failed.".to_string(),
            },
        ];
        for event in events {
            let message = WireMessage::Event(EventEnvelope::new(1, None, event));
            assert_eq!(
                decode_message(&encode_message(&message).unwrap()).unwrap(),
                message
            );
        }
    }

    #[test]
    fn subscribe_cursor_is_preserved() {
        let message = WireMessage::Command(CommandEnvelope::new(
            ControllerCommand::Subscribe {
                after_sequence: Some(42),
            },
            None,
        ));

        let decoded = decode_message(&encode_message(&message).unwrap()).unwrap();

        assert_eq!(decoded, message);
    }
}
