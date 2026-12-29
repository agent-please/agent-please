use agent_please_daemon_protocol::{TaskSnapshot, TaskState};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TaskEvent {
    Start,
    RuntimeStarted { provider: String, tool_count: u32 },
    RuntimeStep { tool_count: u32 },
    StopRequested,
    RuntimeStopped,
    RuntimeCompleted { summary: String },
    RuntimeFailed { message: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TaskEffect {
    StartRuntime { task_id: String, goal: String },
    StopRuntime { task_id: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskTransition {
    pub snapshot: TaskSnapshot,
    pub effects: Vec<TaskEffect>,
}

impl TaskTransition {
    fn state(snapshot: TaskSnapshot) -> Self {
        Self {
            snapshot,
            effects: Vec::new(),
        }
    }

    fn with_effect(snapshot: TaskSnapshot, effect: TaskEffect) -> Self {
        Self {
            snapshot,
            effects: vec![effect],
        }
    }
}

pub struct TaskMachine;

impl TaskMachine {
    pub fn transition(snapshot: &TaskSnapshot, event: TaskEvent) -> TaskTransition {
        let terminal = snapshot.is_terminal();
        match (snapshot.state.clone(), event) {
            (TaskState::Queued, TaskEvent::Start) => {
                let mut next = snapshot.clone();
                next.state = TaskState::Preparing;
                TaskTransition::with_effect(
                    next,
                    TaskEffect::StartRuntime {
                        task_id: snapshot.task_id.as_uuid().to_string(),
                        goal: snapshot.goal.clone(),
                    },
                )
            }
            (
                TaskState::Preparing,
                TaskEvent::RuntimeStarted {
                    provider,
                    tool_count,
                },
            ) => {
                let mut next = snapshot.clone();
                next.state = TaskState::Running;
                next.provider = Some(provider);
                next.tool_count = tool_count;
                TaskTransition::state(next)
            }
            (TaskState::Running, TaskEvent::RuntimeStep { tool_count }) => {
                let mut next = snapshot.clone();
                next.step_count = next.step_count.saturating_add(1);
                next.tool_count = tool_count;
                TaskTransition::state(next)
            }
            (state, TaskEvent::StopRequested)
                if !terminal
                    && matches!(
                        state,
                        TaskState::Queued | TaskState::Preparing | TaskState::Running
                    ) =>
            {
                let mut next = snapshot.clone();
                next.state = TaskState::Stopping;
                TaskTransition::with_effect(
                    next,
                    TaskEffect::StopRuntime {
                        task_id: snapshot.task_id.as_uuid().to_string(),
                    },
                )
            }
            (_, TaskEvent::RuntimeStopped) if !terminal => {
                let mut next = snapshot.clone();
                next.state = TaskState::Stopped;
                TaskTransition::state(next)
            }
            (_, TaskEvent::RuntimeCompleted { summary })
                if !terminal
                    && matches!(
                        snapshot.state,
                        TaskState::Preparing | TaskState::Running | TaskState::Stopping
                    ) =>
            {
                let mut next = snapshot.clone();
                next.state = TaskState::Succeeded;
                next.message = Some(summary);
                TaskTransition::state(next)
            }
            (_, TaskEvent::RuntimeFailed { message }) if !terminal => {
                let mut next = snapshot.clone();
                next.state = TaskState::Failed;
                next.message = Some(message);
                TaskTransition::state(next)
            }
            _ => TaskTransition::state(snapshot.clone()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use agent_please_daemon_protocol::{TaskId, TaskSnapshot};

    fn queued() -> TaskSnapshot {
        TaskSnapshot::queued(TaskId::new(), "Organize my downloads".to_string())
    }

    #[test]
    fn queued_start_prepares_and_requests_runtime() {
        let snapshot = queued();
        let transition = TaskMachine::transition(&snapshot, TaskEvent::Start);

        assert_eq!(transition.snapshot.state, TaskState::Preparing);
        assert_eq!(
            transition.effects,
            vec![TaskEffect::StartRuntime {
                task_id: snapshot.task_id.as_uuid().to_string(),
                goal: snapshot.goal,
            }]
        );
    }

    #[test]
    fn runtime_started_and_steps_advance_running_state() {
        let preparing = TaskMachine::transition(&queued(), TaskEvent::Start).snapshot;
        let running = TaskMachine::transition(
            &preparing,
            TaskEvent::RuntimeStarted {
                provider: "vertex".to_string(),
                tool_count: 3,
            },
        );
        assert_eq!(running.snapshot.state, TaskState::Running);
        assert_eq!(running.snapshot.provider.as_deref(), Some("vertex"));
        assert_eq!(running.snapshot.tool_count, 3);

        let stepped =
            TaskMachine::transition(&running.snapshot, TaskEvent::RuntimeStep { tool_count: 4 });
        assert_eq!(stepped.snapshot.step_count, 1);
        assert_eq!(stepped.snapshot.tool_count, 4);
    }

    #[test]
    fn stop_is_explicit_and_late_completion_does_not_resurrect_task() {
        let running = TaskMachine::transition(
            &TaskMachine::transition(&queued(), TaskEvent::Start).snapshot,
            TaskEvent::RuntimeStarted {
                provider: "azure".to_string(),
                tool_count: 0,
            },
        )
        .snapshot;
        let stopping = TaskMachine::transition(&running, TaskEvent::StopRequested);
        assert_eq!(stopping.snapshot.state, TaskState::Stopping);
        assert_eq!(
            stopping.effects,
            vec![TaskEffect::StopRuntime {
                task_id: running.task_id.as_uuid().to_string(),
            }]
        );

        let stopped =
            TaskMachine::transition(&stopping.snapshot, TaskEvent::RuntimeStopped).snapshot;
        let late = TaskMachine::transition(
            &stopped,
            TaskEvent::RuntimeCompleted {
                summary: "too late".to_string(),
            },
        );
        assert_eq!(late.snapshot, stopped);
    }

    #[test]
    fn failure_and_completion_are_terminal() {
        let preparing = TaskMachine::transition(&queued(), TaskEvent::Start).snapshot;
        let failed = TaskMachine::transition(
            &preparing,
            TaskEvent::RuntimeFailed {
                message: "provider unavailable".to_string(),
            },
        );
        assert_eq!(failed.snapshot.state, TaskState::Failed);
        assert_eq!(
            failed.snapshot.message.as_deref(),
            Some("provider unavailable")
        );

        let completed = TaskMachine::transition(
            &preparing,
            TaskEvent::RuntimeCompleted {
                summary: "done".to_string(),
            },
        );
        assert_eq!(completed.snapshot.state, TaskState::Succeeded);
        assert_eq!(completed.snapshot.message.as_deref(), Some("done"));
    }
}
