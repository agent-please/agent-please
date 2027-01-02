use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::{mpsc, oneshot};

use crate::daemon_machine::{DaemonCore, DaemonError};
use crate::status::{DaemonStatusSnapshot, DaemonStatusTracker};
use crate::supervisor_machine::DaemonSupervisorControl;
use agent_please_daemon_protocol::{CommandEnvelope, ControllerCommand};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum LocalControlRequest {
    Status,
    Reconnect,
    UpdateInstall { tag: String },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum LocalControlResponse {
    Status { status: Box<DaemonStatusSnapshot> },
    Accepted { message: String },
    Error { message: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LocalControlState {
    Reading,
    WaitingForStatus,
    WaitingForReconnect,
    Writing(LocalControlResponse),
    Closed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LocalControlEvent {
    Start,
    RequestReceived(Result<LocalControlRequest, String>),
    StatusLoaded(Result<Box<DaemonStatusSnapshot>, String>),
    ReconnectFinished(Result<(), String>),
    ResponseWritten(Result<(), String>),
    ConnectionClosed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LocalControlEffect {
    ReadRequest,
    QueryActiveTasks,
    RequestReconnect,
    StartUpdate { tag: String },
    WriteResponse(LocalControlResponse),
    Close,
}

struct LocalControlMachine;

impl LocalControlMachine {
    fn transition(
        state: LocalControlState,
        event: LocalControlEvent,
    ) -> (LocalControlState, Vec<LocalControlEffect>) {
        match (state, event) {
            (LocalControlState::Reading, LocalControlEvent::Start) => (
                LocalControlState::Reading,
                vec![LocalControlEffect::ReadRequest],
            ),
            (
                LocalControlState::Reading,
                LocalControlEvent::RequestReceived(Ok(LocalControlRequest::Status)),
            ) => (
                LocalControlState::WaitingForStatus,
                vec![LocalControlEffect::QueryActiveTasks],
            ),
            (
                LocalControlState::Reading,
                LocalControlEvent::RequestReceived(Ok(LocalControlRequest::Reconnect)),
            ) => (
                LocalControlState::WaitingForReconnect,
                vec![LocalControlEffect::RequestReconnect],
            ),
            (
                LocalControlState::Reading,
                LocalControlEvent::RequestReceived(Ok(LocalControlRequest::UpdateInstall { tag })),
            ) => {
                if tag
                    .strip_prefix("daemon-v")
                    .and_then(|version| version.parse::<u64>().ok())
                    .is_none()
                {
                    let response = LocalControlResponse::Error {
                        message: "The update release tag is invalid.".to_string(),
                    };
                    return (
                        LocalControlState::Writing(response.clone()),
                        vec![LocalControlEffect::WriteResponse(response)],
                    );
                }
                let response = LocalControlResponse::Accepted {
                    message: "Update started.".to_string(),
                };
                (
                    LocalControlState::Writing(response.clone()),
                    vec![
                        LocalControlEffect::StartUpdate { tag },
                        LocalControlEffect::WriteResponse(response),
                    ],
                )
            }
            (LocalControlState::Reading, LocalControlEvent::RequestReceived(Err(message))) => {
                let response = LocalControlResponse::Error {
                    message: format!("invalid local control request: {message}"),
                };
                (
                    LocalControlState::Writing(response.clone()),
                    vec![LocalControlEffect::WriteResponse(response)],
                )
            }
            (LocalControlState::WaitingForStatus, LocalControlEvent::StatusLoaded(Ok(status))) => {
                let response = LocalControlResponse::Status { status };
                (
                    LocalControlState::Writing(response.clone()),
                    vec![LocalControlEffect::WriteResponse(response)],
                )
            }
            (
                LocalControlState::WaitingForStatus,
                LocalControlEvent::StatusLoaded(Err(message)),
            ) => {
                let response = LocalControlResponse::Error { message };
                (
                    LocalControlState::Writing(response.clone()),
                    vec![LocalControlEffect::WriteResponse(response)],
                )
            }
            (
                LocalControlState::WaitingForReconnect,
                LocalControlEvent::ReconnectFinished(Ok(())),
            ) => {
                let response = LocalControlResponse::Accepted {
                    message: "Reconnecting.".to_string(),
                };
                (
                    LocalControlState::Writing(response.clone()),
                    vec![LocalControlEffect::WriteResponse(response)],
                )
            }
            (
                LocalControlState::WaitingForReconnect,
                LocalControlEvent::ReconnectFinished(Err(message)),
            ) => {
                let response = LocalControlResponse::Error { message };
                (
                    LocalControlState::Writing(response.clone()),
                    vec![LocalControlEffect::WriteResponse(response)],
                )
            }
            (LocalControlState::Writing(_), LocalControlEvent::ResponseWritten(_)) => {
                (LocalControlState::Closed, vec![LocalControlEffect::Close])
            }
            (LocalControlState::Reading, LocalControlEvent::ConnectionClosed) => {
                (LocalControlState::Closed, Vec::new())
            }
            (state, _) => (state, Vec::new()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LocalControlServerState {
    Idle,
    Binding,
    Listening,
    Failed(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LocalControlServerEvent {
    Start,
    Bound,
    BindFailed(String),
    ClientAccepted,
    AcceptFailed(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LocalControlServerEffect {
    BindSocket,
    AcceptConnection,
    CloseSocket,
}

struct LocalControlServerMachine;

impl LocalControlServerMachine {
    fn transition(
        state: LocalControlServerState,
        event: LocalControlServerEvent,
    ) -> (LocalControlServerState, Vec<LocalControlServerEffect>) {
        match (state, event) {
            (LocalControlServerState::Idle, LocalControlServerEvent::Start) => (
                LocalControlServerState::Binding,
                vec![LocalControlServerEffect::BindSocket],
            ),
            (LocalControlServerState::Binding, LocalControlServerEvent::Bound) => (
                LocalControlServerState::Listening,
                vec![LocalControlServerEffect::AcceptConnection],
            ),
            (LocalControlServerState::Binding, LocalControlServerEvent::BindFailed(message)) => {
                (LocalControlServerState::Failed(message), Vec::new())
            }
            (LocalControlServerState::Listening, LocalControlServerEvent::ClientAccepted) => (
                LocalControlServerState::Listening,
                vec![LocalControlServerEffect::AcceptConnection],
            ),
            (
                LocalControlServerState::Listening,
                LocalControlServerEvent::AcceptFailed(message),
            ) => (
                LocalControlServerState::Failed(message),
                vec![LocalControlServerEffect::CloseSocket],
            ),
            (state, _) => (state, Vec::new()),
        }
    }
}

pub async fn start_local_control(
    socket_path: PathBuf,
    status: DaemonStatusTracker,
    core: DaemonCore,
    reconnect: mpsc::UnboundedSender<DaemonSupervisorControl>,
) -> Result<(), DaemonError> {
    let (bound_sender, bound_receiver) = oneshot::channel();
    let update_status = status.clone();
    let mut update_events = core.subscribe();
    tokio::spawn(async move {
        while let Ok(envelope) = update_events.recv().await {
            match envelope.event {
                agent_please_daemon_protocol::DaemonEvent::UpdateInstalling { .. } => {
                    update_status.set_update_state("installing", None);
                }
                agent_please_daemon_protocol::DaemonEvent::UpdateInstalled { .. } => {
                    update_status.set_update_state("installed", None);
                }
                agent_please_daemon_protocol::DaemonEvent::UpdateFailed { message, .. } => {
                    update_status.set_update_state("failed", Some(message));
                }
                _ => {}
            }
        }
    });
    tokio::spawn(
        LocalControlServerActor {
            socket_path,
            status,
            core,
            reconnect,
            listener: None,
            state: LocalControlServerState::Idle,
        }
        .run(bound_sender),
    );
    bound_receiver.await.map_err(|_| DaemonError {
        message: "the local control server stopped during startup".to_string(),
    })?
}

struct LocalControlServerActor {
    socket_path: PathBuf,
    status: DaemonStatusTracker,
    core: DaemonCore,
    reconnect: mpsc::UnboundedSender<DaemonSupervisorControl>,
    listener: Option<UnixListener>,
    state: LocalControlServerState,
}

impl LocalControlServerActor {
    async fn run(mut self, bound_sender: oneshot::Sender<Result<(), DaemonError>>) {
        let mut bound_sender = Some(bound_sender);
        let (next_state, mut effects) = LocalControlServerMachine::transition(
            self.state.clone(),
            LocalControlServerEvent::Start,
        );
        self.state = next_state;
        loop {
            let pending_effects = std::mem::take(&mut effects);
            for effect in pending_effects {
                let event = match effect {
                    LocalControlServerEffect::BindSocket => match self.bind_listener() {
                        Ok(listener) => {
                            self.listener = Some(listener);
                            if let Some(sender) = bound_sender.take() {
                                let _ = sender.send(Ok(()));
                            }
                            LocalControlServerEvent::Bound
                        }
                        Err(error) => {
                            if let Some(sender) = bound_sender.take() {
                                let _ = sender.send(Err(DaemonError {
                                    message: error.clone(),
                                }));
                            }
                            LocalControlServerEvent::BindFailed(error)
                        }
                    },
                    LocalControlServerEffect::AcceptConnection => {
                        let Some(listener) = &self.listener else {
                            break;
                        };
                        match listener.accept().await {
                            Ok((stream, _)) => {
                                tokio::spawn(
                                    LocalControlConnectionActor {
                                        stream,
                                        status: self.status.clone(),
                                        core: self.core.clone(),
                                        reconnect: self.reconnect.clone(),
                                        state: LocalControlState::Reading,
                                    }
                                    .run(),
                                );
                                LocalControlServerEvent::ClientAccepted
                            }
                            Err(error) => LocalControlServerEvent::AcceptFailed(format!(
                                "local control accept failed: {error}"
                            )),
                        }
                    }
                    LocalControlServerEffect::CloseSocket => {
                        self.listener = None;
                        continue;
                    }
                };
                let (next_state, next_effects) =
                    LocalControlServerMachine::transition(self.state.clone(), event);
                self.state = next_state;
                effects = next_effects;
            }
            if matches!(self.state, LocalControlServerState::Failed(_)) {
                break;
            }
        }
    }

    fn bind_listener(&self) -> Result<UnixListener, String> {
        if let Some(parent) = self.socket_path.parent() {
            fs::create_dir_all(parent).map_err(|error| error.to_string())?;
        }
        if self.socket_path.exists() {
            match std::os::unix::net::UnixStream::connect(&self.socket_path) {
                Ok(_) => {
                    return Err(
                        "another daemon is already using the local control socket".to_string()
                    );
                }
                Err(_) => {
                    fs::remove_file(&self.socket_path).map_err(|error| error.to_string())?;
                }
            }
        }
        let listener = UnixListener::bind(&self.socket_path).map_err(|error| error.to_string())?;
        fs::set_permissions(&self.socket_path, fs::Permissions::from_mode(0o600))
            .map_err(|error| error.to_string())?;
        Ok(listener)
    }
}

struct LocalControlConnectionActor {
    stream: UnixStream,
    status: DaemonStatusTracker,
    core: DaemonCore,
    reconnect: mpsc::UnboundedSender<DaemonSupervisorControl>,
    state: LocalControlState,
}

impl LocalControlConnectionActor {
    async fn run(mut self) {
        let (reader, mut writer) = self.stream.into_split();
        let mut reader = BufReader::new(reader);
        let (next_state, mut effects) =
            LocalControlMachine::transition(self.state.clone(), LocalControlEvent::Start);
        self.state = next_state;
        loop {
            let mut next_event = None;
            let pending_effects = std::mem::take(&mut effects);
            for effect in pending_effects {
                match effect {
                    LocalControlEffect::ReadRequest => {
                        let mut line = String::new();
                        next_event = Some(match reader.read_line(&mut line).await {
                            Ok(0) => LocalControlEvent::ConnectionClosed,
                            Ok(_) => LocalControlEvent::RequestReceived(
                                serde_json::from_str::<LocalControlRequest>(line.trim_end())
                                    .map_err(|error| error.to_string()),
                            ),
                            Err(error) => LocalControlEvent::RequestReceived(Err(format!(
                                "could not read the request: {error}"
                            ))),
                        });
                        break;
                    }
                    LocalControlEffect::QueryActiveTasks => {
                        next_event = Some(match self.core.active_task_count().await {
                            Ok(count) => {
                                self.status.set_active_task_count(count);
                                LocalControlEvent::StatusLoaded(Ok(Box::new(
                                    self.status.snapshot(),
                                )))
                            }
                            Err(error) => LocalControlEvent::StatusLoaded(Err(error.message)),
                        });
                        break;
                    }
                    LocalControlEffect::RequestReconnect => {
                        next_event = Some(LocalControlEvent::ReconnectFinished(
                            self.reconnect
                                .send(DaemonSupervisorControl::Reconnect)
                                .map_err(|_| "The daemon is not running.".to_string()),
                        ));
                        break;
                    }
                    LocalControlEffect::StartUpdate { tag } => {
                        let core = self.core.clone();
                        tokio::spawn(async move {
                            let _ = core
                                .handle_command(CommandEnvelope::new(
                                    ControllerCommand::UpdateInstall { tag },
                                    None,
                                ))
                                .await;
                        });
                    }
                    LocalControlEffect::WriteResponse(response) => {
                        let result = match serde_json::to_string(&response) {
                            Ok(mut encoded) => {
                                encoded.push('\n');
                                writer
                                    .write_all(encoded.as_bytes())
                                    .await
                                    .map_err(|error| error.to_string())
                            }
                            Err(error) => Err(error.to_string()),
                        };
                        next_event = Some(LocalControlEvent::ResponseWritten(result));
                        break;
                    }
                    LocalControlEffect::Close => {
                        return;
                    }
                }
            }
            let Some(event) = next_event else {
                break;
            };
            let (next_state, next_effects) =
                LocalControlMachine::transition(self.state.clone(), event);
            self.state = next_state;
            effects = next_effects;
        }
    }
}

pub fn socket_path(data_directory: &Path) -> PathBuf {
    let data_directory = data_directory
        .canonicalize()
        .unwrap_or_else(|_| data_directory.to_path_buf());
    data_directory.join("daemon.sock")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_control_requests_round_trip() {
        let request: LocalControlRequest =
            serde_json::from_str(r#"{"type":"update_install","tag":"daemon-v81"}"#).unwrap();
        assert_eq!(
            request,
            LocalControlRequest::UpdateInstall {
                tag: "daemon-v81".to_string()
            }
        );
        let status = DaemonStatusSnapshot {
            version: "81".to_string(),
            pid: 42,
            started_at_ms: 1,
            device_name: "Studio Mac".to_string(),
            hostname: "studio-mac".to_string(),
            relay_state: "connected".to_string(),
            last_connected_at_ms: Some(2),
            last_error: None,
            active_task_count: 1,
            available_update: None,
            update_state: "idle".to_string(),
            update_error: None,
        };
        let response = LocalControlResponse::Status {
            status: Box::new(status),
        };
        let encoded = serde_json::to_string(&response).unwrap();
        assert_eq!(
            serde_json::from_str::<LocalControlResponse>(&encoded).unwrap(),
            response
        );
    }

    #[test]
    fn status_request_queries_tasks_before_responding() {
        let (state, effects) = LocalControlMachine::transition(
            LocalControlState::Reading,
            LocalControlEvent::RequestReceived(Ok(LocalControlRequest::Status)),
        );
        assert_eq!(state, LocalControlState::WaitingForStatus);
        assert_eq!(effects, vec![LocalControlEffect::QueryActiveTasks]);
    }

    #[test]
    fn invalid_update_is_rejected_without_starting_an_update() {
        let (_, effects) = LocalControlMachine::transition(
            LocalControlState::Reading,
            LocalControlEvent::RequestReceived(Ok(LocalControlRequest::UpdateInstall {
                tag: "not-a-release".to_string(),
            })),
        );
        assert!(matches!(
            effects.as_slice(),
            [LocalControlEffect::WriteResponse(
                LocalControlResponse::Error { .. }
            )]
        ));
    }

    #[test]
    fn valid_update_starts_then_acknowledges() {
        let (_, effects) = LocalControlMachine::transition(
            LocalControlState::Reading,
            LocalControlEvent::RequestReceived(Ok(LocalControlRequest::UpdateInstall {
                tag: "daemon-v82".to_string(),
            })),
        );
        assert!(matches!(
            effects.as_slice(),
            [
                LocalControlEffect::StartUpdate { .. },
                LocalControlEffect::WriteResponse(LocalControlResponse::Accepted { .. })
            ]
        ));
    }

    #[test]
    fn reconnect_waits_for_the_supervisor_result() {
        let (state, effects) = LocalControlMachine::transition(
            LocalControlState::Reading,
            LocalControlEvent::RequestReceived(Ok(LocalControlRequest::Reconnect)),
        );
        assert_eq!(state, LocalControlState::WaitingForReconnect);
        assert_eq!(effects, vec![LocalControlEffect::RequestReconnect]);

        let (state, effects) =
            LocalControlMachine::transition(state, LocalControlEvent::ReconnectFinished(Ok(())));
        assert!(matches!(state, LocalControlState::Writing(_)));
        assert!(matches!(
            effects.as_slice(),
            [LocalControlEffect::WriteResponse(
                LocalControlResponse::Accepted { .. }
            )]
        ));
    }

    #[test]
    fn server_binds_before_accepting_connections() {
        let (state, effects) = LocalControlServerMachine::transition(
            LocalControlServerState::Idle,
            LocalControlServerEvent::Start,
        );
        assert_eq!(state, LocalControlServerState::Binding);
        assert_eq!(effects, vec![LocalControlServerEffect::BindSocket]);

        let (state, effects) =
            LocalControlServerMachine::transition(state, LocalControlServerEvent::Bound);
        assert_eq!(state, LocalControlServerState::Listening);
        assert_eq!(effects, vec![LocalControlServerEffect::AcceptConnection]);
    }
}
