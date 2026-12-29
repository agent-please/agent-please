use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

use jiff::Timestamp;

use crate::agent_run_machine::{AgentRunContext, AgentRunEffect, AgentRunEvent, AgentRunMachine};
use crate::agent_runtime::{
    AgentRuntime, RuntimeEvent, RuntimeEventSink, RuntimeRequest, RuntimeSession, RuntimeStartError,
};
use crate::providers::{AgentTool, AgentToolCall, AgentToolResult, ToolContent};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnedRuntimeConfiguration {
    pub api_base_url: String,
    pub user_id: String,
    pub auth_token: String,
    pub excluded_providers: Vec<String>,
    pub system_prompt: String,
}

pub trait ToolExecutor: Send + Sync {
    fn tools(&self) -> Vec<AgentTool>;
    fn execute(&self, call: &AgentToolCall) -> AgentToolResult;
}

pub struct NoToolExecutor;

impl ToolExecutor for NoToolExecutor {
    fn tools(&self) -> Vec<AgentTool> {
        Vec::new()
    }

    fn execute(&self, call: &AgentToolCall) -> AgentToolResult {
        AgentToolResult {
            call_id: call.id.clone(),
            name: call.name.clone(),
            content: vec![ToolContent::Text(format!(
                "The tool '{}' is not available.",
                call.name
            ))],
            is_error: true,
        }
    }
}

pub struct OwnedAgentRuntime {
    configuration: Arc<OwnedRuntimeConfiguration>,
    tools: Arc<dyn ToolExecutor>,
}

impl OwnedAgentRuntime {
    pub fn new(configuration: OwnedRuntimeConfiguration, tools: Arc<dyn ToolExecutor>) -> Self {
        Self {
            configuration: Arc::new(configuration),
            tools,
        }
    }
}

impl AgentRuntime for OwnedAgentRuntime {
    fn start(
        &self,
        request: RuntimeRequest,
        sink: RuntimeEventSink,
    ) -> Result<RuntimeSession, RuntimeStartError> {
        let stop_requested = Arc::new(AtomicBool::new(false));
        let actor = OwnedAgentRunActor {
            configuration: Arc::clone(&self.configuration),
            tools: Arc::clone(&self.tools),
            sink,
            stop_requested: Arc::clone(&stop_requested),
        };
        thread::spawn(move || actor.run(request));
        Ok(RuntimeSession::new(stop_requested))
    }
}

struct OwnedAgentRunActor {
    configuration: Arc<OwnedRuntimeConfiguration>,
    tools: Arc<dyn ToolExecutor>,
    sink: RuntimeEventSink,
    stop_requested: Arc<AtomicBool>,
}

impl OwnedAgentRunActor {
    fn run(self, request: RuntimeRequest) {
        let context = AgentRunContext {
            task_id: request.task_id,
            goal: request.goal,
            system_prompt: self.configuration.system_prompt.clone(),
            tools: self.tools.tools(),
            api_base_url: self.configuration.api_base_url.clone(),
            user_id: self.configuration.user_id.clone(),
            auth_token: self.configuration.auth_token.clone(),
            excluded_providers: self.configuration.excluded_providers.clone(),
        };
        let mut transition = AgentRunMachine::start(context);
        let mut state = transition.state;
        let mut effects = transition.effects;
        while !effects.is_empty() {
            if self.stop_requested.load(Ordering::SeqCst) && !state.is_terminal() {
                transition = AgentRunMachine::transition(&state, AgentRunEvent::StopRequested);
                state = transition.state;
                effects = transition.effects;
                continue;
            }
            let effect = effects.remove(0);
            let event = match effect {
                AgentRunEffect::SendSessionRequest { request } => {
                    match request.send("Agent Please") {
                        Ok(body) => AgentRunEvent::SessionResponseReceived {
                            body,
                            now: Timestamp::now(),
                        },
                        Err(message) => AgentRunEvent::RequestFailed { message },
                    }
                }
                AgentRunEffect::SendModelRequest {
                    provider_name,
                    request,
                } => match request.send(&provider_name) {
                    Ok(body) => AgentRunEvent::ModelResponseReceived {
                        body,
                        now: Timestamp::now(),
                    },
                    Err(message) => AgentRunEvent::RequestFailed { message },
                },
                AgentRunEffect::ExecuteTool { call } => AgentRunEvent::ToolFinished {
                    result: self.tools.execute(&call),
                    now: Timestamp::now(),
                },
                AgentRunEffect::EmitStarted {
                    provider,
                    tool_count,
                } => {
                    (self.sink)(RuntimeEvent::Started {
                        provider,
                        tool_count,
                    });
                    continue;
                }
                AgentRunEffect::EmitToolStarted { call } => {
                    (self.sink)(RuntimeEvent::ToolStarted {
                        call_id: call.id,
                        name: call.name,
                        arguments: call.arguments,
                    });
                    continue;
                }
                AgentRunEffect::EmitToolCompleted { result } => {
                    let output = result.text_output();
                    (self.sink)(RuntimeEvent::ToolCompleted {
                        call_id: result.call_id,
                        name: result.name,
                        output,
                        is_error: result.is_error,
                    });
                    continue;
                }
                AgentRunEffect::EmitStep { tool_count } => {
                    (self.sink)(RuntimeEvent::Step { tool_count });
                    continue;
                }
                AgentRunEffect::EmitOutput { text } => {
                    (self.sink)(RuntimeEvent::Output { text });
                    continue;
                }
                AgentRunEffect::EmitCompleted { summary } => {
                    (self.sink)(RuntimeEvent::Completed { summary });
                    continue;
                }
                AgentRunEffect::EmitFailed { message } => {
                    (self.sink)(RuntimeEvent::Failed { message });
                    continue;
                }
                AgentRunEffect::EmitStopped => {
                    (self.sink)(RuntimeEvent::Stopped);
                    continue;
                }
            };
            transition = AgentRunMachine::transition(&state, event);
            state = transition.state;
            effects = transition.effects;
        }
    }
}
