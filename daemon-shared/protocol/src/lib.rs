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

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct ConversationId(Uuid);

impl ConversationId {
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

impl Default for ConversationId {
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConversationMessageRole {
    User,
    Assistant,
    Tool,
    System,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationMessage {
    pub message_id: String,
    pub conversation_id: ConversationId,
    pub task_id: Option<TaskId>,
    pub role: ConversationMessageRole,
    pub text: String,
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationSummary {
    pub conversation_id: ConversationId,
    pub title: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub message_count: u32,
    pub active_task_id: Option<TaskId>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationDetail {
    pub summary: ConversationSummary,
    pub messages: Vec<ConversationMessage>,
    pub tasks: Vec<TaskSnapshot>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ControllerCommand {
    Subscribe {
        after_sequence: Option<u64>,
    },
    ConversationStart {
        conversation_id: ConversationId,
        text: String,
        title: Option<String>,
    },
    ConversationSend {
        conversation_id: ConversationId,
        text: String,
    },
    ConversationList,
    ConversationLoad {
        conversation_id: ConversationId,
    },
    ConversationRename {
        conversation_id: ConversationId,
        title: String,
    },
    ConversationDelete {
        conversation_id: ConversationId,
    },
    TaskStart {
        goal: String,
    },
    TaskStop,
    TaskInput {
        text: String,
    },
    PermissionDecision {
        request_id: String,
        approved: bool,
    },
    UpdateInstall {
        tag: String,
    },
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
    ConversationCreated {
        conversation: ConversationSummary,
    },
    ConversationMessage {
        message: ConversationMessage,
    },
    ConversationList {
        conversations: Vec<ConversationSummary>,
    },
    ConversationSnapshot {
        conversation: ConversationDetail,
    },
    ConversationRenamed {
        conversation: ConversationSummary,
    },
    ConversationDeleted {
        conversation_id: ConversationId,
    },
    ConversationError {
        conversation_id: Option<ConversationId>,
        message: String,
    },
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub conversation_id: Option<ConversationId>,
    pub occurred_at_ms: i64,
    pub event: DaemonEvent,
}

impl EventEnvelope {
    pub fn new(sequence: u64, task_id: Option<TaskId>, event: DaemonEvent) -> Self {
        Self {
            version: PROTOCOL_VERSION,
            sequence,
            task_id,
            conversation_id: None,
            occurred_at_ms: Timestamp::now().as_millisecond(),
            event,
        }
    }

    pub fn for_conversation(
        sequence: u64,
        task_id: Option<TaskId>,
        conversation_id: ConversationId,
        event: DaemonEvent,
    ) -> Self {
        Self {
            version: PROTOCOL_VERSION,
            sequence,
            task_id,
            conversation_id: Some(conversation_id),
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
    fn conversation_commands_and_events_round_trip() {
        let conversation_id = ConversationId::new();
        let task_id = TaskId::new();
        let command = WireMessage::Command(CommandEnvelope::new(
            ControllerCommand::ConversationStart {
                conversation_id,
                text: "Check the deployment".to_string(),
                title: None,
            },
            Some(task_id),
        ));
        assert_eq!(
            decode_message(&encode_message(&command).unwrap()).unwrap(),
            command
        );

        let event = WireMessage::Event(EventEnvelope::for_conversation(
            7,
            Some(task_id),
            conversation_id,
            DaemonEvent::ConversationMessage {
                message: ConversationMessage {
                    message_id: "message-1".to_string(),
                    conversation_id,
                    task_id: Some(task_id),
                    role: ConversationMessageRole::Assistant,
                    text: "The deployment is healthy.".to_string(),
                    created_at_ms: 1234,
                },
            },
        ));
        let decoded = decode_message(&encode_message(&event).unwrap()).unwrap();
        assert_eq!(decoded, event);
        let WireMessage::Event(envelope) = decoded else {
            panic!("expected event");
        };
        assert_eq!(envelope.conversation_id, Some(conversation_id));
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
