use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::agent_run_machine::{AgentRunContext, AgentRunEffect, AgentRunEvent, AgentRunMachine};
use crate::agent_runtime::{
    AgentRuntime, RuntimeEvent, RuntimeEventSink, RuntimeRequest, RuntimeSession, RuntimeStartError,
};
use crate::providers::{AgentTool, AgentToolCall, AgentToolResult, ToolContent};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct DeviceGrantRecord {
    generation: Uuid,
    api_base_url: String,
    user_identifier: String,
    device_identifier: String,
}

pub struct DeviceGrant {
    path: PathBuf,
    record: DeviceGrantRecord,
}

impl DeviceGrant {
    pub fn approve(
        directory: &Path,
        api_base_url: &str,
        user_identifier: &str,
        device_identifier: &str,
    ) -> io::Result<()> {
        let record = DeviceGrantRecord {
            generation: Uuid::new_v4(),
            api_base_url: api_base_url.to_string(),
            user_identifier: user_identifier.to_string(),
            device_identifier: device_identifier.to_string(),
        };
        let contents = serde_json::to_vec(&record)?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(directory.join("remote-access-grant.json"))?;
        file.write_all(&contents)?;
        file.sync_all()
    }

    pub fn revoke(directory: &Path) -> io::Result<()> {
        match fs::remove_file(directory.join("remote-access-grant.json")) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            result => result,
        }
    }

    pub fn load(
        directory: &Path,
        api_base_url: &str,
        user_identifier: &str,
        device_identifier: &str,
    ) -> io::Result<Self> {
        let path = directory.join("remote-access-grant.json");
        let record: DeviceGrantRecord = serde_json::from_slice(&fs::read(&path).map_err(|error| {
            io::Error::new(error.kind(), format!("Cannot read the remote access grant: {error}. Use `approve-remote-access` to grant access locally."))
        })?)?;
        if record.api_base_url != api_base_url
            || record.user_identifier != user_identifier
            || record.device_identifier != device_identifier
        {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "The remote access grant does not match this account, device, and API endpoint.",
            ));
        }
        Ok(Self { path, record })
    }

    fn verify(&self) -> io::Result<()> {
        let current: DeviceGrantRecord = serde_json::from_slice(&fs::read(&self.path)?)?;
        if current == self.record {
            Ok(())
        } else {
            Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "The remote access grant changed; restart the daemon to use a new grant.",
            ))
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnedRuntimeConfiguration {
    pub api_base_url: String,
    pub user_id: String,
    pub auth_token: String,
    pub auth_expires_at_milliseconds: i64,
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
    grant: Arc<DeviceGrant>,
}

impl OwnedAgentRuntime {
    pub fn new(
        configuration: OwnedRuntimeConfiguration,
        tools: Arc<dyn ToolExecutor>,
        grant: Arc<DeviceGrant>,
    ) -> Self {
        Self {
            configuration: Arc::new(configuration),
            tools,
            grant,
        }
    }
}

impl AgentRuntime for OwnedAgentRuntime {
    fn start(
        &self,
        request: RuntimeRequest,
        sink: RuntimeEventSink,
    ) -> Result<RuntimeSession, RuntimeStartError> {
        if self.configuration.auth_expires_at_milliseconds <= Timestamp::now().as_millisecond() {
            return Err(RuntimeStartError {
                message: "The daemon sign-in has expired.".to_string(),
            });
        }
        self.grant.verify().map_err(|error| RuntimeStartError {
            message: format!("Remote access is not authorized: {error}"),
        })?;
        let stop_requested = Arc::new(AtomicBool::new(false));
        let actor = OwnedAgentRunActor {
            configuration: Arc::clone(&self.configuration),
            tools: Arc::clone(&self.tools),
            sink,
            stop_requested: Arc::clone(&stop_requested),
            grant: Arc::clone(&self.grant),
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
    grant: Arc<DeviceGrant>,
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
            if !state.is_terminal() {
                let access = if self.configuration.auth_expires_at_milliseconds
                    <= Timestamp::now().as_millisecond()
                {
                    Err("The daemon sign-in has expired.".to_string())
                } else {
                    self.grant
                        .verify()
                        .map_err(|error| format!("Remote access is not authorized: {error}"))
                };
                if let Err(message) = access {
                    transition = AgentRunMachine::transition(
                        &state,
                        AgentRunEvent::RemoteAccessLost { message },
                    );
                    state = transition.state;
                    effects = transition.effects;
                    continue;
                }
            }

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_revoked_grant_rejects_new_tasks_even_after_reapproval() {
        let directory = tempfile::tempdir().unwrap();
        let directory = directory.path();
        let endpoint = "https://example.test";
        DeviceGrant::approve(directory, endpoint, "account", "device").unwrap();
        let runtime = OwnedAgentRuntime::new(
            OwnedRuntimeConfiguration {
                api_base_url: endpoint.to_string(),
                user_id: "account".to_string(),
                auth_token: "test-token".to_string(),
                auth_expires_at_milliseconds: i64::MAX,
                excluded_providers: Vec::new(),
                system_prompt: String::new(),
            },
            Arc::new(NoToolExecutor),
            Arc::new(DeviceGrant::load(directory, endpoint, "account", "device").unwrap()),
        );
        DeviceGrant::revoke(directory).unwrap();
        DeviceGrant::approve(directory, endpoint, "account", "device").unwrap();

        let result = runtime.start(
            RuntimeRequest {
                task_id: agent_please_daemon_protocol::TaskId::new(),
                goal: "test revoked access".to_string(),
            },
            Arc::new(|_| panic!("a rejected run must not emit runtime events")),
        );
        assert!(
            matches!(result, Err(error) if error.message.contains("remote access grant changed"))
        );
    }

    #[test]
    fn revocation_and_reapproval_do_not_reauthorize_an_existing_daemon() {
        let directory = tempfile::tempdir().unwrap();
        let directory = directory.path();
        let endpoint = "https://example.test";
        assert!(DeviceGrant::load(directory, endpoint, "account", "device").is_err());
        DeviceGrant::approve(directory, endpoint, "account", "device").unwrap();
        assert!(DeviceGrant::load(directory, endpoint, "other-account", "device").is_err());
        assert!(DeviceGrant::load(directory, endpoint, "account", "other-device").is_err());
        assert!(DeviceGrant::load(directory, "https://other.test", "account", "device").is_err());
        let original = DeviceGrant::load(directory, endpoint, "account", "device").unwrap();
        original.verify().unwrap();
        DeviceGrant::revoke(directory).unwrap();
        assert!(original.verify().is_err());
        DeviceGrant::approve(directory, endpoint, "account", "device").unwrap();
        assert!(original.verify().is_err());
        DeviceGrant::load(directory, endpoint, "account", "device")
            .unwrap()
            .verify()
            .unwrap();
    }
}
