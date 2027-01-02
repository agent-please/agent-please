use std::collections::{BTreeMap, HashMap, HashSet};

use agent_please_daemon_protocol::{
    ConversationDetail, ConversationId, ConversationMessage, ConversationMessageRole,
    ConversationSummary, DaemonEvent, EventEnvelope, TaskId, TaskSnapshot,
};

use crate::agent_runtime::RuntimeEvent;
use crate::task_machine::{TaskEffect, TaskEvent, TaskMachine};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConversationRecord {
    pub summary: ConversationSummary,
    pub messages: Vec<ConversationMessage>,
    pub task_ids: Vec<TaskId>,
}

#[derive(Debug, Clone, Default)]
pub struct ConversationRegistry {
    records: BTreeMap<ConversationId, ConversationRecord>,
    task_conversations: HashMap<TaskId, ConversationId>,
    output_tasks: HashSet<TaskId>,
}

impl ConversationRegistry {
    pub fn from_events(events: &[EventEnvelope]) -> Self {
        let mut registry = Self::default();
        for event in events {
            registry.apply(event);
        }
        registry
    }

    pub fn apply(&mut self, envelope: &EventEnvelope) {
        if let (Some(conversation_id), Some(task_id)) = (envelope.conversation_id, envelope.task_id)
        {
            self.link_task(conversation_id, task_id);
        }
        match &envelope.event {
            DaemonEvent::ConversationCreated { conversation } => {
                self.records
                    .entry(conversation.conversation_id)
                    .or_insert_with(|| ConversationRecord {
                        summary: conversation.clone(),
                        messages: Vec::new(),
                        task_ids: Vec::new(),
                    });
            }
            DaemonEvent::ConversationMessage { message } => {
                if let Some(task_id) = message.task_id {
                    self.link_task(message.conversation_id, task_id);
                }
                if let Some(record) = self.records.get_mut(&message.conversation_id)
                    && !record
                        .messages
                        .iter()
                        .any(|existing| existing.message_id == message.message_id)
                {
                    record.messages.push(message.clone());
                    record.summary.updated_at_ms =
                        record.summary.updated_at_ms.max(message.created_at_ms);
                }
            }
            DaemonEvent::ConversationRenamed { conversation } => {
                if let Some(record) = self.records.get_mut(&conversation.conversation_id) {
                    record.summary.title = conversation.title.clone();
                    record.summary.updated_at_ms =
                        record.summary.updated_at_ms.max(conversation.updated_at_ms);
                }
            }
            DaemonEvent::ConversationDeleted { conversation_id } => {
                self.records.remove(conversation_id);
            }
            DaemonEvent::TaskSnapshot(snapshot) => {
                if let Some(conversation_id) = envelope.conversation_id {
                    self.link_task(conversation_id, snapshot.task_id);
                }
            }
            DaemonEvent::TaskOutput { .. } => {
                if let Some(task_id) = envelope.task_id {
                    self.output_tasks.insert(task_id);
                }
            }
            _ => {}
        }
    }

    fn link_task(&mut self, conversation_id: ConversationId, task_id: TaskId) {
        self.task_conversations.insert(task_id, conversation_id);
        if let Some(record) = self.records.get_mut(&conversation_id)
            && !record.task_ids.contains(&task_id)
        {
            record.task_ids.push(task_id);
        }
    }

    pub fn conversation_for_task(&self, task_id: TaskId) -> Option<ConversationId> {
        self.task_conversations.get(&task_id).copied()
    }

    pub fn contains(&self, conversation_id: ConversationId) -> bool {
        self.records.contains_key(&conversation_id)
    }

    pub fn has_active_task(
        &self,
        conversation_id: ConversationId,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
    ) -> bool {
        self.records.get(&conversation_id).is_some_and(|record| {
            record.task_ids.iter().any(|task_id| {
                snapshots
                    .get(task_id)
                    .is_some_and(|snapshot| !snapshot.is_terminal())
            })
        })
    }

    pub fn summaries(&self, snapshots: &HashMap<TaskId, TaskSnapshot>) -> Vec<ConversationSummary> {
        let mut conversations = self
            .records
            .values()
            .map(|record| self.summary(record, snapshots))
            .collect::<Vec<_>>();
        conversations.sort_by(|left, right| {
            right
                .updated_at_ms
                .cmp(&left.updated_at_ms)
                .then_with(|| left.title.cmp(&right.title))
        });
        conversations
    }

    pub fn detail(
        &self,
        conversation_id: ConversationId,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
    ) -> Option<ConversationDetail> {
        let record = self.records.get(&conversation_id)?;
        let tasks = record
            .task_ids
            .iter()
            .filter_map(|task_id| snapshots.get(task_id).cloned())
            .collect();
        Some(ConversationDetail {
            summary: self.summary(record, snapshots),
            messages: record.messages.clone(),
            tasks,
        })
    }

    fn summary(
        &self,
        record: &ConversationRecord,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
    ) -> ConversationSummary {
        let mut summary = record.summary.clone();
        summary.message_count = record.messages.len() as u32;
        summary.active_task_id = record
            .task_ids
            .iter()
            .rev()
            .find(|task_id| {
                snapshots
                    .get(*task_id)
                    .is_some_and(|snapshot| !snapshot.is_terminal())
            })
            .copied();
        summary
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ConversationEffect {
    Persist {
        task_id: Option<TaskId>,
        conversation_id: ConversationId,
        event: DaemonEvent,
    },
    StartRuntime {
        task_id: TaskId,
        goal: String,
    },
    Respond(DaemonEvent),
}

pub struct ConversationStartInput<'a> {
    pub registry: &'a ConversationRegistry,
    pub snapshots: &'a HashMap<TaskId, TaskSnapshot>,
    pub conversation_id: ConversationId,
    pub task_id: TaskId,
    pub text: String,
    pub title: Option<String>,
    pub message_id: String,
    pub now_ms: i64,
}

pub struct ConversationSendInput<'a> {
    pub registry: &'a ConversationRegistry,
    pub snapshots: &'a HashMap<TaskId, TaskSnapshot>,
    pub conversation_id: ConversationId,
    pub task_id: TaskId,
    pub text: String,
    pub message_id: String,
    pub now_ms: i64,
}

pub struct ConversationRuntimeInput<'a> {
    pub registry: &'a ConversationRegistry,
    pub task_id: TaskId,
    pub event: &'a RuntimeEvent,
    pub message_id: String,
    pub now_ms: i64,
}

pub struct ConversationMachine;

impl ConversationMachine {
    pub fn start(input: ConversationStartInput<'_>) -> Result<Vec<ConversationEffect>, String> {
        let ConversationStartInput {
            registry,
            snapshots,
            conversation_id,
            task_id,
            text,
            title,
            message_id,
            now_ms,
        } = input;
        let text = text.trim();
        if text.is_empty() {
            return Err("a conversation message is required".to_string());
        }
        if registry.contains(conversation_id) {
            return Err("a conversation with this id already exists".to_string());
        }
        if snapshots.contains_key(&task_id) {
            return Err("a task with this id already exists".to_string());
        }
        let title = title
            .map(|value| value.trim().to_string())
            .filter(|value| !value.is_empty())
            .unwrap_or_else(|| {
                let title = text.trim();
                if title.chars().count() <= 60 {
                    title.to_string()
                } else {
                    format!("{}…", title.chars().take(57).collect::<String>())
                }
            });
        let summary = ConversationSummary {
            conversation_id,
            title,
            created_at_ms: now_ms,
            updated_at_ms: now_ms,
            message_count: 0,
            active_task_id: Some(task_id),
        };
        let message = ConversationMessage {
            message_id,
            conversation_id,
            task_id: Some(task_id),
            role: ConversationMessageRole::User,
            text: text.to_string(),
            created_at_ms: now_ms,
        };
        let queued = TaskSnapshot::queued(task_id, text.to_string());
        let transition = TaskMachine::transition(&queued, TaskEvent::Start);
        let start_runtime = transition
            .effects
            .into_iter()
            .find_map(|effect| match effect {
                TaskEffect::StartRuntime { goal, .. } => {
                    Some(ConversationEffect::StartRuntime { task_id, goal })
                }
                TaskEffect::StopRuntime { .. } => None,
            });
        let mut effects = vec![
            ConversationEffect::Persist {
                task_id: None,
                conversation_id,
                event: DaemonEvent::ConversationCreated {
                    conversation: summary,
                },
            },
            ConversationEffect::Persist {
                task_id: Some(task_id),
                conversation_id,
                event: DaemonEvent::ConversationMessage { message },
            },
            ConversationEffect::Persist {
                task_id: Some(task_id),
                conversation_id,
                event: DaemonEvent::TaskSnapshot(queued),
            },
            ConversationEffect::Persist {
                task_id: Some(task_id),
                conversation_id,
                event: DaemonEvent::TaskSnapshot(transition.snapshot),
            },
        ];
        effects.extend(start_runtime);
        Ok(effects)
    }

    pub fn send(input: ConversationSendInput<'_>) -> Result<Vec<ConversationEffect>, String> {
        let ConversationSendInput {
            registry,
            snapshots,
            conversation_id,
            task_id,
            text,
            message_id,
            now_ms,
        } = input;
        let text = text.trim();
        if text.is_empty() {
            return Err("a conversation message is required".to_string());
        }
        if !registry.contains(conversation_id) {
            return Err("the conversation does not exist".to_string());
        }
        if registry.has_active_task(conversation_id, snapshots) {
            return Err("the conversation already has an active task".to_string());
        }
        if snapshots.contains_key(&task_id) {
            return Err("a task with this id already exists".to_string());
        }
        let message = ConversationMessage {
            message_id,
            conversation_id,
            task_id: Some(task_id),
            role: ConversationMessageRole::User,
            text: text.to_string(),
            created_at_ms: now_ms,
        };
        let queued = TaskSnapshot::queued(task_id, text.to_string());
        let transition = TaskMachine::transition(&queued, TaskEvent::Start);
        let start_runtime = transition
            .effects
            .into_iter()
            .find_map(|effect| match effect {
                TaskEffect::StartRuntime { goal, .. } => {
                    Some(ConversationEffect::StartRuntime { task_id, goal })
                }
                TaskEffect::StopRuntime { .. } => None,
            });
        let mut effects = vec![
            ConversationEffect::Persist {
                task_id: Some(task_id),
                conversation_id,
                event: DaemonEvent::ConversationMessage { message },
            },
            ConversationEffect::Persist {
                task_id: Some(task_id),
                conversation_id,
                event: DaemonEvent::TaskSnapshot(queued),
            },
            ConversationEffect::Persist {
                task_id: Some(task_id),
                conversation_id,
                event: DaemonEvent::TaskSnapshot(transition.snapshot),
            },
        ];
        effects.extend(start_runtime);
        Ok(effects)
    }

    pub fn list(
        registry: &ConversationRegistry,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
    ) -> Vec<ConversationEffect> {
        vec![ConversationEffect::Respond(DaemonEvent::ConversationList {
            conversations: registry.summaries(snapshots),
        })]
    }

    pub fn load(
        registry: &ConversationRegistry,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
        conversation_id: ConversationId,
    ) -> Vec<ConversationEffect> {
        let event = registry
            .detail(conversation_id, snapshots)
            .map(|conversation| DaemonEvent::ConversationSnapshot { conversation })
            .unwrap_or_else(|| DaemonEvent::ConversationError {
                conversation_id: Some(conversation_id),
                message: "the conversation does not exist".to_string(),
            });
        vec![ConversationEffect::Respond(event)]
    }

    pub fn rename(
        registry: &ConversationRegistry,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
        conversation_id: ConversationId,
        title: String,
        now_ms: i64,
    ) -> Result<Vec<ConversationEffect>, String> {
        let title = title.trim();
        if title.is_empty() {
            return Err("a conversation title is required".to_string());
        }
        let Some(mut conversation) = registry
            .summaries(snapshots)
            .into_iter()
            .find(|conversation| conversation.conversation_id == conversation_id)
        else {
            return Err("the conversation does not exist".to_string());
        };
        conversation.title = title.to_string();
        conversation.updated_at_ms = now_ms;
        Ok(vec![ConversationEffect::Persist {
            task_id: None,
            conversation_id,
            event: DaemonEvent::ConversationRenamed { conversation },
        }])
    }

    pub fn delete(
        registry: &ConversationRegistry,
        snapshots: &HashMap<TaskId, TaskSnapshot>,
        conversation_id: ConversationId,
    ) -> Result<Vec<ConversationEffect>, String> {
        if !registry.contains(conversation_id) {
            return Err("the conversation does not exist".to_string());
        }
        if registry.has_active_task(conversation_id, snapshots) {
            return Err("stop the active task before deleting this conversation".to_string());
        }
        Ok(vec![ConversationEffect::Persist {
            task_id: None,
            conversation_id,
            event: DaemonEvent::ConversationDeleted { conversation_id },
        }])
    }

    pub fn runtime_event(input: ConversationRuntimeInput<'_>) -> Option<ConversationEffect> {
        let ConversationRuntimeInput {
            registry,
            task_id,
            event,
            message_id,
            now_ms,
        } = input;
        let conversation_id = registry.conversation_for_task(task_id)?;
        let (role, text) = match event {
            RuntimeEvent::Output { text } => (ConversationMessageRole::Assistant, text.clone()),
            RuntimeEvent::Completed { summary } if !registry.output_tasks.contains(&task_id) => {
                (ConversationMessageRole::Assistant, summary.clone())
            }
            RuntimeEvent::Failed { message } => (
                ConversationMessageRole::System,
                format!("The task failed: {message}"),
            ),
            RuntimeEvent::Stopped => (
                ConversationMessageRole::System,
                "The task was stopped.".to_string(),
            ),
            _ => return None,
        };
        Some(ConversationEffect::Persist {
            task_id: Some(task_id),
            conversation_id,
            event: DaemonEvent::ConversationMessage {
                message: ConversationMessage {
                    message_id,
                    conversation_id,
                    task_id: Some(task_id),
                    role,
                    text,
                    created_at_ms: now_ms,
                },
            },
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use agent_please_daemon_protocol::TaskState;

    fn registry_with_conversation() -> (ConversationRegistry, ConversationId, TaskId) {
        let conversation_id = ConversationId::new();
        let task_id = TaskId::new();
        let mut registry = ConversationRegistry::default();
        registry.apply(&EventEnvelope::for_conversation(
            1,
            None,
            conversation_id,
            DaemonEvent::ConversationCreated {
                conversation: ConversationSummary {
                    conversation_id,
                    title: "Check the deployment".to_string(),
                    created_at_ms: 10,
                    updated_at_ms: 10,
                    message_count: 0,
                    active_task_id: None,
                },
            },
        ));
        registry.apply(&EventEnvelope::for_conversation(
            2,
            Some(task_id),
            conversation_id,
            DaemonEvent::ConversationMessage {
                message: ConversationMessage {
                    message_id: "message-1".to_string(),
                    conversation_id,
                    task_id: Some(task_id),
                    role: ConversationMessageRole::User,
                    text: "Check the deployment".to_string(),
                    created_at_ms: 10,
                },
            },
        ));
        (registry, conversation_id, task_id)
    }

    #[test]
    fn start_creates_the_conversation_message_and_task() {
        let registry = ConversationRegistry::default();
        let snapshots = HashMap::new();
        let conversation_id = ConversationId::new();
        let task_id = TaskId::new();
        let effects = ConversationMachine::start(ConversationStartInput {
            registry: &registry,
            snapshots: &snapshots,
            conversation_id,
            task_id,
            text: "  Check the deployment  ".to_string(),
            title: None,
            message_id: "message-1".to_string(),
            now_ms: 42,
        })
        .unwrap();

        assert_eq!(effects.len(), 5);
        assert!(matches!(
            &effects[0],
            ConversationEffect::Persist {
                event: DaemonEvent::ConversationCreated { conversation },
                ..
            } if conversation.title == "Check the deployment"
        ));
        assert!(matches!(
            &effects[1],
            ConversationEffect::Persist {
                event: DaemonEvent::ConversationMessage { message },
                ..
            } if message.text == "Check the deployment"
        ));
        assert!(matches!(
            effects.last(),
            Some(ConversationEffect::StartRuntime { task_id: started, goal })
                if *started == task_id && goal == "Check the deployment"
        ));
    }

    #[test]
    fn follow_up_requires_an_idle_conversation() {
        let (registry, conversation_id, task_id) = registry_with_conversation();
        let mut snapshots = HashMap::new();
        snapshots.insert(
            task_id,
            TaskSnapshot {
                task_id,
                goal: "Check the deployment".to_string(),
                state: TaskState::Running,
                provider: Some("echo".to_string()),
                step_count: 0,
                tool_count: 0,
                message: None,
            },
        );

        let error = ConversationMachine::send(ConversationSendInput {
            registry: &registry,
            snapshots: &snapshots,
            conversation_id,
            task_id: TaskId::new(),
            text: "What changed?".to_string(),
            message_id: "message-2".to_string(),
            now_ms: 50,
        })
        .unwrap_err();
        assert_eq!(error, "the conversation already has an active task");
    }

    #[test]
    fn conversation_history_survives_journal_reopen() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("daemon.sqlite3");
        let conversation_id = ConversationId::new();
        let task_id = TaskId::new();
        {
            let mut journal = crate::journal::SqliteTaskJournal::open(&path).unwrap();
            journal
                .append_in_conversation(
                    None,
                    Some(conversation_id),
                    DaemonEvent::ConversationCreated {
                        conversation: ConversationSummary {
                            conversation_id,
                            title: "Check the deployment".to_string(),
                            created_at_ms: 10,
                            updated_at_ms: 10,
                            message_count: 0,
                            active_task_id: None,
                        },
                    },
                )
                .unwrap();
            journal
                .append_in_conversation(
                    Some(task_id),
                    Some(conversation_id),
                    DaemonEvent::ConversationMessage {
                        message: ConversationMessage {
                            message_id: "message-1".to_string(),
                            conversation_id,
                            task_id: Some(task_id),
                            role: ConversationMessageRole::User,
                            text: "Check the deployment".to_string(),
                            created_at_ms: 11,
                        },
                    },
                )
                .unwrap();
        }

        let journal = crate::journal::SqliteTaskJournal::open(&path).unwrap();
        let events = journal.events_after(0, 100).unwrap();
        let registry = ConversationRegistry::from_events(&events);
        let detail = registry.detail(conversation_id, &HashMap::new()).unwrap();
        assert_eq!(detail.summary.title, "Check the deployment");
        assert_eq!(detail.messages.len(), 1);
        assert_eq!(detail.messages[0].text, "Check the deployment");
    }

    #[test]
    fn runtime_output_becomes_an_assistant_message() {
        let (registry, conversation_id, task_id) = registry_with_conversation();
        let effect = ConversationMachine::runtime_event(ConversationRuntimeInput {
            registry: &registry,
            task_id,
            event: &RuntimeEvent::Output {
                text: "Everything is healthy.".to_string(),
            },
            message_id: "message-2".to_string(),
            now_ms: 60,
        });
        assert!(matches!(
            effect,
            Some(ConversationEffect::Persist {
                conversation_id: actual,
                event: DaemonEvent::ConversationMessage { message },
                ..
            }) if actual == conversation_id
                && message.role == ConversationMessageRole::Assistant
                && message.text == "Everything is healthy."
        ));
    }
}
