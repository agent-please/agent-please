use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use agent_please_daemon_protocol::TaskId;
use serde_json::Value;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuntimeRequest {
    pub task_id: TaskId,
    pub goal: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RuntimeEvent {
    Started {
        provider: String,
        tool_count: u32,
    },
    Step {
        tool_count: u32,
    },
    ToolStarted {
        call_id: String,
        name: String,
        arguments: Value,
    },
    ToolCompleted {
        call_id: String,
        name: String,
        output: String,
        is_error: bool,
    },
    Output {
        text: String,
    },
    Completed {
        summary: String,
    },
    Failed {
        message: String,
    },
    Stopped,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuntimeStartError {
    pub message: String,
}

impl std::fmt::Display for RuntimeStartError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for RuntimeStartError {}

pub type RuntimeEventSink = Arc<dyn Fn(RuntimeEvent) + Send + Sync>;

pub struct RuntimeSession {
    stop_requested: Arc<AtomicBool>,
}

impl RuntimeSession {
    pub fn new(stop_requested: Arc<AtomicBool>) -> Self {
        Self { stop_requested }
    }

    pub fn request_stop(&self) {
        self.stop_requested.store(true, Ordering::SeqCst);
    }
}

pub trait AgentRuntime: Send + Sync {
    fn start(
        &self,
        request: RuntimeRequest,
        sink: RuntimeEventSink,
    ) -> Result<RuntimeSession, RuntimeStartError>;
}
