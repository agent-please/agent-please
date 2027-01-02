use agent_please_daemon_protocol::{CommandEnvelope, EventEnvelope, WireMessage};
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use url::Url;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PeerRole {
    Desktop,
    Controller,
}

impl PeerRole {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Desktop => "desktop",
            Self::Controller => "controller",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PeerDevice {
    pub id: String,
    pub role: PeerRole,
    pub name: String,
    #[serde(default)]
    pub hostname: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayConfiguration {
    pub base_url: String,
    pub user_id: String,
    pub device_id: String,
    pub device_name: String,
    pub device_hostname: String,
    pub role: PeerRole,
    pub auth_token: String,
}

pub fn system_hostname() -> Option<String> {
    let hostname = hostname::get().ok()?.to_string_lossy().trim().to_string();
    (!hostname.is_empty()).then_some(hostname)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelayEvent {
    Connected,
    Disconnected {
        reason: Option<String>,
    },
    Presence {
        devices: Vec<PeerDevice>,
    },
    Command {
        from: PeerDevice,
        envelope: CommandEnvelope,
    },
    Event {
        from: PeerDevice,
        envelope: EventEnvelope,
    },
    Error {
        code: String,
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayError {
    pub message: String,
}

impl std::fmt::Display for RelayError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for RelayError {}

impl From<url::ParseError> for RelayError {
    fn from(error: url::ParseError) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

impl From<tokio_tungstenite::tungstenite::Error> for RelayError {
    fn from(error: tokio_tungstenite::tungstenite::Error) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

impl From<tokio_tungstenite::tungstenite::http::header::InvalidHeaderValue> for RelayError {
    fn from(error: tokio_tungstenite::tungstenite::http::header::InvalidHeaderValue) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

impl From<serde_json::Error> for RelayError {
    fn from(error: serde_json::Error) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelayConnectionState {
    Connecting,
    Connected { awaiting_pong: bool },
    Disconnected { reason: Option<String> },
    Closed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelayConnectionEvent {
    SocketOpened,
    SocketClosed {
        reason: Option<String>,
    },
    MessageReceived(RelayEvent),
    Send {
        target_device_id: Option<String>,
        message: WireMessage,
    },
    HeartbeatElapsed,
    HeartbeatPongReceived,
    StopRequested,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelayConnectionEffect {
    Emit(Box<RelayEvent>),
    SendFrame(String),
    SendPing,
    Close,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RelayConnectionTransition {
    pub state: RelayConnectionState,
    pub effects: Vec<RelayConnectionEffect>,
}

pub struct RelayConnectionMachine;

impl RelayConnectionMachine {
    pub fn start() -> RelayConnectionTransition {
        RelayConnectionTransition {
            state: RelayConnectionState::Connecting,
            effects: Vec::new(),
        }
    }

    pub fn transition(
        state: &RelayConnectionState,
        event: RelayConnectionEvent,
    ) -> RelayConnectionTransition {
        if matches!(state, RelayConnectionState::Closed) {
            return RelayConnectionTransition {
                state: state.clone(),
                effects: Vec::new(),
            };
        }
        match (state, event) {
            (RelayConnectionState::Connecting, RelayConnectionEvent::SocketOpened) => {
                RelayConnectionTransition {
                    state: RelayConnectionState::Connected {
                        awaiting_pong: false,
                    },
                    effects: vec![RelayConnectionEffect::Emit(Box::new(RelayEvent::Connected))],
                }
            }
            (
                RelayConnectionState::Connected { awaiting_pong },
                RelayConnectionEvent::MessageReceived(event),
            ) => RelayConnectionTransition {
                state: RelayConnectionState::Connected {
                    awaiting_pong: *awaiting_pong,
                },
                effects: vec![RelayConnectionEffect::Emit(Box::new(event))],
            },
            (
                RelayConnectionState::Connected { .. },
                RelayConnectionEvent::HeartbeatPongReceived,
            ) => RelayConnectionTransition {
                state: RelayConnectionState::Connected {
                    awaiting_pong: false,
                },
                effects: Vec::new(),
            },
            (
                RelayConnectionState::Connected {
                    awaiting_pong: false,
                },
                RelayConnectionEvent::HeartbeatElapsed,
            ) => RelayConnectionTransition {
                state: RelayConnectionState::Connected {
                    awaiting_pong: true,
                },
                effects: vec![RelayConnectionEffect::SendPing],
            },
            (
                RelayConnectionState::Connected {
                    awaiting_pong: true,
                },
                RelayConnectionEvent::HeartbeatElapsed,
            ) => RelayConnectionTransition {
                state: RelayConnectionState::Disconnected {
                    reason: Some("the relay heartbeat timed out".to_string()),
                },
                effects: vec![
                    RelayConnectionEffect::Emit(Box::new(RelayEvent::Disconnected {
                        reason: Some("the relay heartbeat timed out".to_string()),
                    })),
                    RelayConnectionEffect::Close,
                ],
            },
            (
                RelayConnectionState::Connected { awaiting_pong },
                RelayConnectionEvent::Send {
                    target_device_id,
                    message,
                },
            ) => match encode_outbound(target_device_id, message) {
                Ok(frame) => RelayConnectionTransition {
                    state: RelayConnectionState::Connected {
                        awaiting_pong: *awaiting_pong,
                    },
                    effects: vec![RelayConnectionEffect::SendFrame(frame)],
                },
                Err(error) => RelayConnectionTransition {
                    state: RelayConnectionState::Connected {
                        awaiting_pong: *awaiting_pong,
                    },
                    effects: vec![RelayConnectionEffect::Emit(Box::new(RelayEvent::Error {
                        code: "encoding_failed".to_string(),
                        message: error.message,
                    }))],
                },
            },
            (
                RelayConnectionState::Connected { .. },
                RelayConnectionEvent::SocketClosed { reason },
            ) => RelayConnectionTransition {
                state: RelayConnectionState::Disconnected {
                    reason: reason.clone(),
                },
                effects: vec![RelayConnectionEffect::Emit(Box::new(
                    RelayEvent::Disconnected { reason },
                ))],
            },
            (_, RelayConnectionEvent::StopRequested) => RelayConnectionTransition {
                state: RelayConnectionState::Closed,
                effects: vec![
                    RelayConnectionEffect::Emit(Box::new(RelayEvent::Disconnected {
                        reason: Some("the connection was closed".to_string()),
                    })),
                    RelayConnectionEffect::Close,
                ],
            },
            (state, _) => RelayConnectionTransition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }
}

pub struct RelayConnection {
    control: mpsc::UnboundedSender<RelayConnectionEvent>,
    task: Option<JoinHandle<()>>,
}

impl RelayConnection {
    pub fn send_command(
        &self,
        target_device_id: Option<&str>,
        envelope: CommandEnvelope,
    ) -> Result<(), RelayError> {
        self.send(target_device_id, WireMessage::Command(envelope))
    }

    pub fn send_event(
        &self,
        target_device_id: Option<&str>,
        envelope: EventEnvelope,
    ) -> Result<(), RelayError> {
        self.send(target_device_id, WireMessage::Event(envelope))
    }

    fn send(&self, target_device_id: Option<&str>, message: WireMessage) -> Result<(), RelayError> {
        self.control
            .send(RelayConnectionEvent::Send {
                target_device_id: target_device_id.map(str::to_string),
                message,
            })
            .map_err(|error| RelayError {
                message: error.to_string(),
            })
    }

    pub async fn close(mut self) {
        let _ = self.control.send(RelayConnectionEvent::StopRequested);
        if let Some(task) = self.task.take() {
            let _ = task.await;
        }
    }
}

pub fn signaling_url(configuration: &RelayConfiguration) -> Result<Url, RelayError> {
    let mut url = Url::parse(&configuration.base_url)?;
    let scheme = match url.scheme() {
        "https" | "wss" => "wss",
        "http" | "ws" => "ws",
        other => {
            return Err(RelayError {
                message: format!("unsupported signaling URL scheme: {other}"),
            });
        }
    };
    url.set_scheme(scheme).map_err(|_| RelayError {
        message: "the signaling URL scheme could not be changed".to_string(),
    })?;
    url.path_segments_mut()
        .map_err(|_| RelayError {
            message: "the signaling URL cannot be a base".to_string(),
        })?
        .clear()
        .push("user")
        .push(&configuration.user_id)
        .push("signaling");
    url.query_pairs_mut()
        .clear()
        .append_pair("role", configuration.role.as_str())
        .append_pair("deviceId", &configuration.device_id)
        .append_pair("deviceName", &configuration.device_name)
        .append_pair("hostname", &configuration.device_hostname);
    Ok(url)
}

pub async fn connect(
    configuration: RelayConfiguration,
    events: mpsc::Sender<RelayEvent>,
) -> Result<RelayConnection, RelayError> {
    let url = signaling_url(&configuration)?;
    let mut request = url.as_str().into_client_request()?;
    request.headers_mut().insert(
        "Authorization",
        format!("Bearer {}", configuration.auth_token).parse()?,
    );
    let (socket, _) = tokio_tungstenite::connect_async(request).await?;
    let (mut writer, mut reader) = socket.split();
    let (control, mut control_receiver) = mpsc::unbounded_channel::<RelayConnectionEvent>();
    let task = tokio::spawn(async move {
        let mut heartbeat = tokio::time::interval(std::time::Duration::from_secs(10));
        heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        heartbeat.tick().await;
        let mut transition = RelayConnectionMachine::transition(
            &RelayConnectionMachine::start().state,
            RelayConnectionEvent::SocketOpened,
        );
        let mut state = transition.state;
        let mut effects = transition.effects;
        loop {
            while !effects.is_empty() {
                match effects.remove(0) {
                    RelayConnectionEffect::Emit(event) => {
                        let _ = events.try_send(*event);
                    }
                    RelayConnectionEffect::SendFrame(frame) => {
                        if let Err(error) = writer.send(Message::Text(frame.into())).await {
                            transition = RelayConnectionMachine::transition(
                                &state,
                                RelayConnectionEvent::SocketClosed {
                                    reason: Some(error.to_string()),
                                },
                            );
                            state = transition.state;
                            effects = transition.effects;
                        }
                    }
                    RelayConnectionEffect::SendPing => {
                        match tokio::time::timeout(
                            std::time::Duration::from_secs(5),
                            writer.send(Message::Ping(Vec::new().into())),
                        )
                        .await
                        {
                            Ok(Ok(())) => {}
                            Ok(Err(error)) => {
                                transition = RelayConnectionMachine::transition(
                                    &state,
                                    RelayConnectionEvent::SocketClosed {
                                        reason: Some(error.to_string()),
                                    },
                                );
                                state = transition.state;
                                effects = transition.effects;
                            }
                            Err(_) => {
                                transition = RelayConnectionMachine::transition(
                                    &state,
                                    RelayConnectionEvent::SocketClosed {
                                        reason: Some(
                                            "the relay heartbeat send timed out".to_string(),
                                        ),
                                    },
                                );
                                state = transition.state;
                                effects = transition.effects;
                            }
                        }
                    }
                    RelayConnectionEffect::Close => {
                        let _ = writer.close().await;
                        return;
                    }
                }
            }
            if matches!(
                state,
                RelayConnectionState::Closed | RelayConnectionState::Disconnected { .. }
            ) {
                let _ = writer.close().await;
                return;
            }
            tokio::select! {
                control = control_receiver.recv() => {
                    let event = control.unwrap_or(RelayConnectionEvent::StopRequested);
                    transition = RelayConnectionMachine::transition(&state, event);
                    state = transition.state;
                    effects = transition.effects;
                }
                incoming = reader.next() => {
                    let event = match incoming {
                        Some(Ok(Message::Text(text))) => {
                            decode_relay_event(&text)
                                .map(RelayConnectionEvent::MessageReceived)
                        }
                        Some(Ok(Message::Pong(_))) => {
                            Some(RelayConnectionEvent::HeartbeatPongReceived)
                        }
                        Some(Ok(Message::Close(frame))) => {
                            Some(RelayConnectionEvent::SocketClosed {
                                reason: frame.map(|value| value.reason.to_string()),
                            })
                        }
                        Some(Ok(_)) => None,
                        Some(Err(error)) => Some(RelayConnectionEvent::SocketClosed {
                            reason: Some(error.to_string()),
                        }),
                        None => Some(RelayConnectionEvent::SocketClosed {
                            reason: None,
                        }),
                    };
                    if let Some(event) = event {
                        transition = RelayConnectionMachine::transition(&state, event);
                        state = transition.state;
                        effects = transition.effects;
                    }
                }
                _ = heartbeat.tick() => {
                    transition = RelayConnectionMachine::transition(
                        &state,
                        RelayConnectionEvent::HeartbeatElapsed,
                    );
                    state = transition.state;
                    effects = transition.effects;
                }
            }
        }
    });
    Ok(RelayConnection {
        control,
        task: Some(task),
    })
}

fn encode_outbound(
    target_device_id: Option<String>,
    message: WireMessage,
) -> Result<String, RelayError> {
    let (kind, payload) = match message {
        WireMessage::Command(envelope) => ("agent.command", serde_json::to_value(envelope)?),
        WireMessage::Event(envelope) => ("agent.event", serde_json::to_value(envelope)?),
    };
    let mut value = serde_json::json!({
        "type": kind,
        "payload": payload,
    });
    if let Some(target_device_id) = target_device_id {
        value["to"] = serde_json::Value::String(target_device_id);
    }
    Ok(serde_json::to_string(&value)?)
}

fn decode_relay_event(text: &str) -> Option<RelayEvent> {
    let value: serde_json::Value = serde_json::from_str(text).ok()?;
    let kind = value.get("type")?.as_str()?;
    match kind {
        "presence" => {
            let devices = serde_json::from_value(value.get("devices")?.clone()).ok()?;
            Some(RelayEvent::Presence { devices })
        }
        "agent.command" => {
            let from = serde_json::from_value(value.get("from")?.clone()).ok()?;
            let envelope = serde_json::from_value(value.get("payload")?.clone()).ok()?;
            Some(RelayEvent::Command { from, envelope })
        }
        "agent.event" => {
            let from = serde_json::from_value(value.get("from")?.clone()).ok()?;
            let envelope = serde_json::from_value(value.get("payload")?.clone()).ok()?;
            Some(RelayEvent::Event { from, envelope })
        }
        "error" => {
            let error = value.get("error")?;
            Some(RelayEvent::Error {
                code: error.get("code")?.as_str()?.to_string(),
                message: error.get("message")?.as_str()?.to_string(),
            })
        }
        _ => None,
    }
}

pub fn encode_frame(
    target_device_id: Option<&str>,
    message: &WireMessage,
) -> Result<String, RelayError> {
    let message = match message {
        WireMessage::Command(envelope) => WireMessage::Command(envelope.clone()),
        WireMessage::Event(envelope) => WireMessage::Event(envelope.clone()),
    };
    encode_outbound(target_device_id.map(str::to_string), message)
}

pub fn decode_frame(text: &str) -> Option<RelayEvent> {
    decode_relay_event(text)
}

#[cfg(test)]
mod tests {
    use super::*;
    use agent_please_daemon_protocol::ControllerCommand;

    fn configuration() -> RelayConfiguration {
        RelayConfiguration {
            base_url: "https://api.agentp.lease".to_string(),
            user_id: "user-123".to_string(),
            device_id: "desktop-1".to_string(),
            device_name: "Studio Mac".to_string(),
            device_hostname: "studio-mac.local".to_string(),
            role: PeerRole::Desktop,
            auth_token: "secret".to_string(),
        }
    }

    #[test]
    fn signaling_url_uses_authenticated_user_path_and_device_query() {
        let url = signaling_url(&configuration()).unwrap();
        assert_eq!(url.scheme(), "wss");
        assert_eq!(url.path(), "/user/user-123/signaling");
        assert_eq!(
            url.query(),
            Some("role=desktop&deviceId=desktop-1&deviceName=Studio+Mac&hostname=studio-mac.local")
        );
    }

    #[test]
    fn command_frame_routes_to_the_requested_desktop() {
        let frame = encode_frame(
            Some("desktop-1"),
            &WireMessage::Command(CommandEnvelope::new(
                ControllerCommand::TaskStart {
                    goal: "Organize files".to_string(),
                },
                None,
            )),
        )
        .unwrap();

        let value: serde_json::Value = serde_json::from_str(&frame).unwrap();
        assert_eq!(value["type"], "agent.command");
        assert_eq!(value["to"], "desktop-1");
        assert_eq!(
            value["payload"]["command"]["task_start"]["goal"],
            "Organize files"
        );
    }

    #[test]
    fn socket_open_connects_and_emits_connected() {
        let start = RelayConnectionMachine::start();
        let transition =
            RelayConnectionMachine::transition(&start.state, RelayConnectionEvent::SocketOpened);
        assert_eq!(
            transition.state,
            RelayConnectionState::Connected {
                awaiting_pong: false
            }
        );
        assert_eq!(
            transition.effects,
            vec![RelayConnectionEffect::Emit(Box::new(RelayEvent::Connected))]
        );
    }

    #[test]
    fn sends_are_encoded_while_connected() {
        let transition = RelayConnectionMachine::transition(
            &RelayConnectionState::Connected {
                awaiting_pong: false,
            },
            RelayConnectionEvent::Send {
                target_device_id: Some("desktop-1".to_string()),
                message: WireMessage::Command(CommandEnvelope::new(ControllerCommand::Ping, None)),
            },
        );
        let [RelayConnectionEffect::SendFrame(frame)] = transition.effects.as_slice() else {
            panic!("expected a single frame");
        };
        assert!(frame.contains("\"type\":\"agent.command\""));
        assert!(frame.contains("\"to\":\"desktop-1\""));
    }

    #[test]
    fn heartbeat_disconnects_when_pong_does_not_arrive() {
        let connected = RelayConnectionState::Connected {
            awaiting_pong: false,
        };
        let ping =
            RelayConnectionMachine::transition(&connected, RelayConnectionEvent::HeartbeatElapsed);
        assert_eq!(
            ping.state,
            RelayConnectionState::Connected {
                awaiting_pong: true
            }
        );
        assert_eq!(ping.effects, vec![RelayConnectionEffect::SendPing]);

        let timed_out =
            RelayConnectionMachine::transition(&ping.state, RelayConnectionEvent::HeartbeatElapsed);
        assert!(matches!(
            timed_out.state,
            RelayConnectionState::Disconnected { .. }
        ));
        assert!(matches!(
            timed_out.effects.as_slice(),
            [
                RelayConnectionEffect::Emit(event),
                RelayConnectionEffect::Close
            ] if matches!(event.as_ref(), RelayEvent::Disconnected { .. })
        ));

        let pong = RelayConnectionMachine::transition(
            &ping.state,
            RelayConnectionEvent::HeartbeatPongReceived,
        );
        assert_eq!(
            pong.state,
            RelayConnectionState::Connected {
                awaiting_pong: false
            }
        );
    }

    #[test]
    fn socket_close_disconnects_and_ignores_later_events() {
        let transition = RelayConnectionMachine::transition(
            &RelayConnectionState::Connected {
                awaiting_pong: false,
            },
            RelayConnectionEvent::SocketClosed {
                reason: Some("gone".to_string()),
            },
        );
        assert!(matches!(
            transition.state,
            RelayConnectionState::Disconnected { .. }
        ));
        assert!(matches!(
            transition.effects.as_slice(),
            [RelayConnectionEffect::Emit(event)]
                if matches!(event.as_ref(), RelayEvent::Disconnected { .. })
        ));

        let late = RelayConnectionMachine::transition(
            &transition.state,
            RelayConnectionEvent::SocketOpened,
        );
        assert_eq!(late.state, transition.state);
        assert!(late.effects.is_empty());
    }
}
