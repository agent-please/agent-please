use agent_please_daemon_protocol::TaskId;
use jiff::Timestamp;
use serde_json::json;

const MAXIMUM_AGENT_STEPS: u32 = 64;

use crate::providers::{
    AgentMessage, AgentTool, AgentToolCall, AgentToolResult, ModelTurn, ProviderHttpRequest,
    ProviderSession,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentRunContext {
    pub task_id: TaskId,
    pub goal: String,
    pub system_prompt: String,
    pub tools: Vec<AgentTool>,
    pub api_base_url: String,
    pub user_id: String,
    pub auth_token: String,
    pub excluded_providers: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AgentRunState {
    CreatingSession {
        context: AgentRunContext,
    },
    RequestingModel {
        context: AgentRunContext,
        session: ProviderSession,
        messages: Vec<AgentMessage>,
        step_count: u32,
    },
    ExecutingTools {
        context: AgentRunContext,
        session: ProviderSession,
        messages: Vec<AgentMessage>,
        step_count: u32,
        pending_calls: Vec<AgentToolCall>,
        next_call_index: usize,
        results: Vec<AgentToolResult>,
    },
    Completed {
        context: AgentRunContext,
        summary: String,
    },
    Failed {
        context: AgentRunContext,
        message: String,
    },
    Stopped {
        context: AgentRunContext,
    },
}

impl AgentRunState {
    pub fn context(&self) -> &AgentRunContext {
        match self {
            Self::CreatingSession { context }
            | Self::RequestingModel { context, .. }
            | Self::ExecutingTools { context, .. }
            | Self::Completed { context, .. }
            | Self::Failed { context, .. }
            | Self::Stopped { context } => context,
        }
    }

    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            Self::Completed { .. } | Self::Failed { .. } | Self::Stopped { .. }
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AgentRunEvent {
    SessionResponseReceived {
        body: String,
        now: Timestamp,
    },
    ModelResponseReceived {
        body: String,
        now: Timestamp,
    },
    RequestFailed {
        message: String,
    },
    ToolFinished {
        result: AgentToolResult,
        now: Timestamp,
    },
    StopRequested,
    RemoteAccessLost {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AgentRunEffect {
    SendSessionRequest {
        request: ProviderHttpRequest,
    },
    SendModelRequest {
        provider_name: String,
        request: ProviderHttpRequest,
    },
    ExecuteTool {
        call: AgentToolCall,
    },
    EmitStarted {
        provider: String,
        tool_count: u32,
    },
    EmitToolStarted {
        call: AgentToolCall,
    },
    EmitToolCompleted {
        result: AgentToolResult,
    },
    EmitStep {
        tool_count: u32,
    },
    EmitOutput {
        text: String,
    },
    EmitCompleted {
        summary: String,
    },
    EmitFailed {
        message: String,
    },
    EmitStopped,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentRunTransition {
    pub state: AgentRunState,
    pub effects: Vec<AgentRunEffect>,
}

pub struct AgentRunMachine;

impl AgentRunMachine {
    pub fn start(context: AgentRunContext) -> AgentRunTransition {
        let request = session_request(&context);
        AgentRunTransition {
            state: AgentRunState::CreatingSession {
                context: context.clone(),
            },
            effects: vec![AgentRunEffect::SendSessionRequest { request }],
        }
    }

    pub fn transition(state: &AgentRunState, event: AgentRunEvent) -> AgentRunTransition {
        if state.is_terminal() {
            return AgentRunTransition {
                state: state.clone(),
                effects: Vec::new(),
            };
        }
        match (state, event) {
            (
                AgentRunState::CreatingSession { context },
                AgentRunEvent::SessionResponseReceived { body, now },
            ) => {
                let session = match ProviderSession::from_response(&body) {
                    Ok(session) => session,
                    Err(message) => return failed(context.clone(), message),
                };
                let messages = vec![AgentMessage::User {
                    text: context.goal.clone(),
                }];
                match model_request_effect(
                    &session,
                    &messages,
                    &context.tools,
                    &context.system_prompt,
                    now,
                ) {
                    Ok(request_effect) => AgentRunTransition {
                        state: AgentRunState::RequestingModel {
                            context: context.clone(),
                            session: session.clone(),
                            messages,
                            step_count: 0,
                        },
                        effects: vec![
                            AgentRunEffect::EmitStarted {
                                provider: session.provider,
                                tool_count: context.tools.len() as u32,
                            },
                            request_effect,
                        ],
                    },
                    Err(message) => failed(context.clone(), message),
                }
            }
            (
                AgentRunState::CreatingSession { context },
                AgentRunEvent::RequestFailed { message },
            ) => failed(context.clone(), message),
            (
                AgentRunState::RequestingModel {
                    context,
                    session: _,
                    messages,
                    step_count,
                },
                AgentRunEvent::SessionResponseReceived { body, now },
            ) => {
                let refreshed = match ProviderSession::from_response(&body) {
                    Ok(session) => session,
                    Err(message) => return failed(context.clone(), message),
                };
                match model_request_effect(
                    &refreshed,
                    messages,
                    &context.tools,
                    &context.system_prompt,
                    now,
                ) {
                    Ok(request_effect) => AgentRunTransition {
                        state: AgentRunState::RequestingModel {
                            context: context.clone(),
                            session: refreshed,
                            messages: messages.clone(),
                            step_count: *step_count,
                        },
                        effects: vec![request_effect],
                    },
                    Err(message) => failed(context.clone(), message),
                }
            }
            (
                AgentRunState::RequestingModel { context, .. },
                AgentRunEvent::RequestFailed { message },
            ) => failed(context.clone(), message),
            (
                AgentRunState::RequestingModel {
                    context,
                    session,
                    messages,
                    step_count,
                },
                AgentRunEvent::ModelResponseReceived { body, now },
            ) => {
                let turn = match session.transport.parse_turn(&body) {
                    Ok(turn) => turn,
                    Err(message) => return failed(context.clone(), message),
                };
                match turn {
                    ModelTurn::Message(text) => AgentRunTransition {
                        state: AgentRunState::Completed {
                            context: context.clone(),
                            summary: text.clone(),
                        },
                        effects: vec![
                            AgentRunEffect::EmitOutput { text: text.clone() },
                            AgentRunEffect::EmitCompleted { summary: text },
                        ],
                    },
                    ModelTurn::ToolCalls(calls) => {
                        tool_calls_transition(context, session, messages, *step_count, calls, now)
                    }
                }
            }
            (
                AgentRunState::ExecutingTools {
                    context,
                    session,
                    messages,
                    step_count,
                    pending_calls,
                    next_call_index,
                    results,
                },
                AgentRunEvent::ToolFinished { result, now },
            ) => {
                let mut next_results = results.clone();
                next_results.push(result.clone());
                if let Some(next_call) = pending_calls.get(*next_call_index).cloned() {
                    return AgentRunTransition {
                        state: AgentRunState::ExecutingTools {
                            context: context.clone(),
                            session: session.clone(),
                            messages: messages.clone(),
                            step_count: *step_count,
                            pending_calls: pending_calls.clone(),
                            next_call_index: next_call_index + 1,
                            results: next_results,
                        },
                        effects: vec![
                            AgentRunEffect::EmitToolCompleted {
                                result: result.clone(),
                            },
                            AgentRunEffect::EmitToolStarted {
                                call: next_call.clone(),
                            },
                            AgentRunEffect::ExecuteTool { call: next_call },
                        ],
                    };
                }
                let mut next_messages = messages.clone();
                next_messages.push(AgentMessage::ToolResults {
                    results: next_results,
                });
                let next_step_count = step_count.saturating_add(1);
                match model_request_effect(
                    session,
                    &next_messages,
                    &context.tools,
                    &context.system_prompt,
                    now,
                ) {
                    Ok(request_effect) => AgentRunTransition {
                        state: AgentRunState::RequestingModel {
                            context: context.clone(),
                            session: session.clone(),
                            messages: next_messages,
                            step_count: next_step_count,
                        },
                        effects: vec![
                            AgentRunEffect::EmitToolCompleted { result },
                            AgentRunEffect::EmitStep {
                                tool_count: context.tools.len() as u32,
                            },
                            request_effect,
                        ],
                    },
                    Err(message) => failed(context.clone(), message),
                }
            }
            (state, AgentRunEvent::RemoteAccessLost { message }) => {
                failed(state.context().clone(), message)
            }
            (state, AgentRunEvent::StopRequested) => AgentRunTransition {
                state: AgentRunState::Stopped {
                    context: state.context().clone(),
                },
                effects: vec![AgentRunEffect::EmitStopped],
            },
            (state, _) => AgentRunTransition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }
}

fn session_request(context: &AgentRunContext) -> ProviderHttpRequest {
    let mut payload = json!({});
    if !context.excluded_providers.is_empty() {
        payload["excludedProviders"] = json!(context.excluded_providers);
    }
    let body = json!({
        "type": "thinking.session.requested",
        "payload": payload,
    });
    ProviderHttpRequest {
        url: format!(
            "{}/user/{}/transition",
            context.api_base_url.trim_end_matches('/'),
            context.user_id
        ),
        headers: vec![
            ("content-type".to_string(), "application/json".to_string()),
            (
                "authorization".to_string(),
                format!("Bearer {}", context.auth_token),
            ),
        ],
        body: serde_json::to_vec(&body).unwrap_or_else(|_| b"{}".to_vec()),
    }
}

fn model_request_effect(
    session: &ProviderSession,
    messages: &[AgentMessage],
    tools: &[AgentTool],
    system_prompt: &str,
    now: Timestamp,
) -> Result<AgentRunEffect, String> {
    let request = session
        .transport
        .request(messages, tools, system_prompt, now)?;
    Ok(AgentRunEffect::SendModelRequest {
        provider_name: session.transport.provider_name().to_string(),
        request,
    })
}

fn tool_calls_transition(
    context: &AgentRunContext,
    session: &ProviderSession,
    messages: &[AgentMessage],
    step_count: u32,
    calls: Vec<AgentToolCall>,
    now: Timestamp,
) -> AgentRunTransition {
    if step_count >= MAXIMUM_AGENT_STEPS {
        return failed(
            context.clone(),
            format!("the agent exceeded the maximum of {MAXIMUM_AGENT_STEPS} steps"),
        );
    }
    let mut next_messages = messages.to_vec();
    next_messages.push(AgentMessage::ToolCalls {
        calls: calls.clone(),
    });
    let Some(first_call) = calls.first().cloned() else {
        return match model_request_effect(
            session,
            &next_messages,
            &context.tools,
            &context.system_prompt,
            now,
        ) {
            Ok(request_effect) => AgentRunTransition {
                state: AgentRunState::RequestingModel {
                    context: context.clone(),
                    session: session.clone(),
                    messages: next_messages,
                    step_count,
                },
                effects: vec![request_effect],
            },
            Err(message) => failed(context.clone(), message),
        };
    };
    AgentRunTransition {
        state: AgentRunState::ExecutingTools {
            context: context.clone(),
            session: session.clone(),
            messages: next_messages,
            step_count,
            pending_calls: calls,
            next_call_index: 1,
            results: Vec::new(),
        },
        effects: vec![
            AgentRunEffect::EmitToolStarted {
                call: first_call.clone(),
            },
            AgentRunEffect::ExecuteTool { call: first_call },
        ],
    }
}

fn failed(context: AgentRunContext, message: String) -> AgentRunTransition {
    AgentRunTransition {
        state: AgentRunState::Failed {
            context,
            message: message.clone(),
        },
        effects: vec![AgentRunEffect::EmitFailed { message }],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn context() -> AgentRunContext {
        AgentRunContext {
            task_id: TaskId::new(),
            goal: "Find the answer".to_string(),
            system_prompt: "Be useful".to_string(),
            tools: vec![AgentTool {
                name: "search".to_string(),
                description: "Search".to_string(),
                input_schema: json!({ "type": "object" }),
            }],
            api_base_url: "https://api.agentp.lease".to_string(),
            user_id: "user".to_string(),
            auth_token: "token".to_string(),
            excluded_providers: Vec::new(),
        }
    }

    fn now() -> Timestamp {
        "2026-12-30T00:00:00Z".parse().unwrap()
    }

    fn session_body() -> String {
        r#"{
            "type": "thinking.session.created",
            "payload": {
                "sessionId": "session",
                "provider": "azure-gpt-sol",
                "transport": {
                    "type": "azure.responses",
                    "endpoint": "https://example.com",
                    "deployment": "model",
                    "accessToken": "token",
                    "expiresAt": "2026-12-30T01:00:00Z"
                }
            }
        }"#
        .to_string()
    }

    #[test]
    fn session_response_starts_the_first_model_request() {
        let start = AgentRunMachine::start(context());
        assert!(matches!(
            start.effects.as_slice(),
            [AgentRunEffect::SendSessionRequest { .. }]
        ));
        let transition = AgentRunMachine::transition(
            &start.state,
            AgentRunEvent::SessionResponseReceived {
                body: session_body(),
                now: now(),
            },
        );
        assert!(matches!(
            transition.state,
            AgentRunState::RequestingModel { .. }
        ));
        assert!(matches!(
            transition.effects.as_slice(),
            [
                AgentRunEffect::EmitStarted { .. },
                AgentRunEffect::SendModelRequest { .. }
            ]
        ));
    }

    #[test]
    fn model_tool_calls_execute_tools_and_resume_the_model() {
        let requesting = AgentRunMachine::transition(
            &AgentRunMachine::start(context()).state,
            AgentRunEvent::SessionResponseReceived {
                body: session_body(),
                now: now(),
            },
        )
        .state;
        let response = r#"{
            "output": [
                { "type": "function_call", "call_id": "call-1", "name": "search", "arguments": "{}" }
            ]
        }"#;
        let executing = AgentRunMachine::transition(
            &requesting,
            AgentRunEvent::ModelResponseReceived {
                body: response.to_string(),
                now: now(),
            },
        );
        assert!(matches!(
            executing.state,
            AgentRunState::ExecutingTools { .. }
        ));
        assert!(matches!(
            executing.effects.as_slice(),
            [
                AgentRunEffect::EmitToolStarted { .. },
                AgentRunEffect::ExecuteTool { .. }
            ]
        ));

        let revoked = AgentRunMachine::transition(
            &executing.state,
            AgentRunEvent::RemoteAccessLost {
                message: "Device grant revoked".to_string(),
            },
        );
        assert!(matches!(revoked.state, AgentRunState::Failed { .. }));
        assert!(matches!(
            revoked.effects.as_slice(),
            [AgentRunEffect::EmitFailed { message }] if message == "Device grant revoked"
        ));

        let result = AgentToolResult {
            call_id: "call-1".to_string(),
            name: "search".to_string(),
            content: vec![crate::providers::ToolContent::Text("result".to_string())],
            is_error: false,
        };
        let resumed = AgentRunMachine::transition(
            &executing.state,
            AgentRunEvent::ToolFinished { result, now: now() },
        );
        assert!(matches!(
            resumed.effects.as_slice(),
            [
                AgentRunEffect::EmitToolCompleted { .. },
                AgentRunEffect::EmitStep { .. },
                AgentRunEffect::SendModelRequest { .. }
            ]
        ));
    }

    #[test]
    fn stop_is_terminal_and_ignores_late_model_results() {
        let requesting = AgentRunMachine::transition(
            &AgentRunMachine::start(context()).state,
            AgentRunEvent::SessionResponseReceived {
                body: session_body(),
                now: now(),
            },
        )
        .state;
        let stopped = AgentRunMachine::transition(&requesting, AgentRunEvent::StopRequested);
        assert!(matches!(stopped.state, AgentRunState::Stopped { .. }));
        let late = AgentRunMachine::transition(
            &stopped.state,
            AgentRunEvent::ModelResponseReceived {
                body: "{}".to_string(),
                now: now(),
            },
        );
        assert_eq!(late.state, stopped.state);
        assert!(late.effects.is_empty());
    }

    #[test]
    fn request_failures_are_terminal() {
        let start = AgentRunMachine::start(context());
        let failed = AgentRunMachine::transition(
            &start.state,
            AgentRunEvent::RequestFailed {
                message: "HTTP 500".to_string(),
            },
        );
        assert!(matches!(failed.state, AgentRunState::Failed { .. }));
        assert!(matches!(
            failed.effects.as_slice(),
            [AgentRunEffect::EmitFailed { .. }]
        ));
    }
}
