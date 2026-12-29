use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;
use std::sync::mpsc::{Receiver, Sender};
use std::thread;
use std::time::{SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::models::{
    LiveProvider, LiveSessionRequest, LiveSessionRequestedRequest, LiveTransport,
    UserTransitionRequest, UserTransitionResponse, live_session_requested_request,
};
use crate::routes::computer_use::computer_use_machine::{
    ConfirmAction, Request as ComputerUseRequest,
};
use crate::routes::conversations::conversation_machine::{
    ConversationMessage, ConversationRecord, ConversationStorage,
};
use crate::shared::transport::perform_user_transition;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LiveTransportKind {
    RelayWebSocket { url: String },
    Unsupported,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LiveSession {
    pub session_id: String,
    pub provider: LiveProvider,
    pub transport: LiveTransportKind,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PendingConversation {
    pub run_id: String,
    pub conversation_id: String,
    pub user_id: String,
    pub context: Option<String>,
    pub started_at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TranscriptMessage {
    pub id: String,
    pub role: String,
    pub text: String,
    pub timestamp: i64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VisualKind {
    Camera,
    Screen,
}

impl VisualKind {
    pub fn label(self) -> &'static str {
        match self {
            Self::Camera => "Camera",
            Self::Screen => "Screen",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum VisualState {
    Off,
    Starting(VisualKind),
    Active(VisualKind),
    Failed { kind: VisualKind, message: String },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PendingComputerUseConfirmation {
    pub id: String,
    pub call_id: String,
    pub goal: String,
    pub risk: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LiveContext {
    pub run_id: String,
    pub conversation_id: String,
    pub user_id: String,
    pub session: LiveSession,
    pub started_at: i64,
    pub transcript: Vec<TranscriptMessage>,
    pub muted: bool,
    pub visual: VisualState,
    pub computer_use_confirmation: Option<PendingComputerUseConfirmation>,
}

impl LiveContext {
    fn new(pending: PendingConversation, session: LiveSession) -> Self {
        Self {
            run_id: pending.run_id,
            conversation_id: pending.conversation_id,
            user_id: pending.user_id,
            session,
            started_at: pending.started_at,
            transcript: Vec::new(),
            muted: false,
            visual: VisualState::Off,
            computer_use_confirmation: None,
        }
    }

    fn conversation_record(&self) -> ConversationRecord {
        ConversationRecord::new(
            self.conversation_id.clone(),
            self.user_id.clone(),
            Some(self.session.provider.to_string()),
            self.started_at,
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as i64,
            self.transcript
                .iter()
                .map(|message| ConversationMessage {
                    id: message.id.clone(),
                    role: message.role.clone(),
                    text: message.text.clone(),
                    timestamp: message.timestamp,
                })
                .collect(),
        )
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum State {
    Idle,
    RequestingPermission {
        pending: PendingConversation,
    },
    CreatingSession {
        pending: PendingConversation,
    },
    Connecting {
        context: LiveContext,
    },
    Listening {
        context: LiveContext,
    },
    Thinking {
        context: LiveContext,
    },
    Speaking {
        context: LiveContext,
    },
    Ended {
        context: LiveContext,
        reason: Option<String>,
    },
    Failed {
        context: Option<LiveContext>,
        message: String,
        retryable: bool,
    },
}

#[derive(Clone)]
pub struct ConnectionHandle {
    pub send_audio: Arc<dyn Fn(Vec<u8>) -> Result<(), String> + Send + Sync>,
    pub send_video: Arc<dyn Fn(Vec<u8>, String) -> Result<(), String> + Send + Sync>,
    pub send_tool_response: Arc<dyn Fn(String, String, String) -> Result<(), String> + Send + Sync>,
    pub close: Arc<dyn Fn() + Send + Sync>,
}

impl std::fmt::Debug for ConnectionHandle {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("ConnectionHandle")
    }
}

#[derive(Clone)]
pub struct AudioHandle {
    pub stop_capture: Arc<dyn Fn() + Send + Sync>,
    pub play: Arc<dyn Fn(Vec<u8>) + Send + Sync>,
    pub flush: Arc<dyn Fn() + Send + Sync>,
    pub stop: Arc<dyn Fn() + Send + Sync>,
}

impl std::fmt::Debug for AudioHandle {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("AudioHandle")
    }
}

#[derive(Clone)]
pub struct VisualCaptureHandle {
    pub kind: VisualKind,
    pub stop: Arc<dyn Fn() + Send + Sync>,
}

impl std::fmt::Debug for VisualCaptureHandle {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("VisualCaptureHandle")
            .field("kind", &self.kind)
            .finish()
    }
}

#[derive(Clone)]
pub enum Event {
    StartRequested {
        user_id: String,
        context: Option<String>,
    },
    StartPrepared(PendingConversation),
    PermissionCompleted {
        run_id: String,
        result: Result<(), String>,
    },
    SessionCreated {
        run_id: String,
        result: Result<LiveSession, String>,
    },
    ConnectionEstablished {
        run_id: String,
        result: Result<ConnectionHandle, String>,
    },
    TransportOpened {
        run_id: String,
    },
    TransportClosed {
        run_id: String,
    },
    TransportFailed {
        run_id: String,
        message: String,
    },
    RelayFrame {
        run_id: String,
        data: Vec<u8>,
    },
    AudioStarted {
        run_id: String,
        result: Result<AudioHandle, String>,
    },
    AudioCaptured {
        run_id: String,
        data: Vec<u8>,
    },
    AudioFailed {
        run_id: String,
        message: String,
    },
    MuteToggled,
    EndRequested,
    VisualStartRequested(VisualKind),
    VisualStopRequested,
    VisualCaptureStarted {
        run_id: String,
        kind: VisualKind,
        result: Result<VisualCaptureHandle, String>,
    },
    VisualFrameCaptured {
        run_id: String,
        data: Vec<u8>,
        mime_type: String,
    },
    SearchCompleted {
        run_id: String,
        call_id: String,
        result: Result<String, String>,
    },
    ComputerUseCompleted {
        run_id: String,
        call_id: String,
        result: Result<String, String>,
    },
    ComputerUseConfirmationRequested {
        run_id: String,
        confirmation: PendingComputerUseConfirmation,
        responder: Sender<bool>,
    },
    ComputerUseConfirmationResolved {
        run_id: String,
        confirmation_id: String,
        approved: bool,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    RequestPermission {
        run_id: String,
    },
    CreateSession {
        pending: PendingConversation,
    },
    Connect {
        run_id: String,
        session: LiveSession,
    },
    StartAudio {
        run_id: String,
    },
    SendAudio {
        data: Vec<u8>,
    },
    PlayAudio {
        data: Vec<u8>,
    },
    FlushAudio,
    StopAudio,
    Disconnect,
    SaveConversation {
        record: ConversationRecord,
    },
    SendVideo {
        data: Vec<u8>,
        mime_type: String,
    },
    StartVisual {
        run_id: String,
        kind: VisualKind,
    },
    StopVisual,
    SendToolResponse {
        name: String,
        call_id: String,
        response_json: String,
    },
    RunSearch {
        run_id: String,
        call_id: String,
        query: String,
    },
    RunComputerUse {
        run_id: String,
        call_id: String,
        goal: String,
        inputs: BTreeMap<String, String>,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub type ConnectActor =
    dyn Fn(LiveSession, Sender<Event>, String) -> Result<ConnectionHandle, String> + Send + Sync;
pub type StartAudioActor =
    dyn Fn(Sender<Event>, String) -> Result<AudioHandle, String> + Send + Sync;
pub type StartVisualActor =
    dyn Fn(VisualKind, Sender<Event>, String) -> Result<VisualCaptureHandle, String> + Send + Sync;
pub type RunComputerUseActor =
    dyn Fn(String, BTreeMap<String, String>, ConfirmAction) -> Result<String, String> + Send + Sync;

pub struct Actors {
    pub request_permission: Arc<dyn Fn() -> Result<(), String> + Send + Sync>,
    pub create_session:
        Arc<dyn Fn(PendingConversation) -> Result<LiveSession, String> + Send + Sync>,
    pub connect: Arc<ConnectActor>,
    pub start_audio: Arc<StartAudioActor>,
    pub save_conversation: Arc<dyn Fn(ConversationRecord) -> Result<(), String> + Send + Sync>,
    pub start_visual: Arc<StartVisualActor>,
    pub search: Arc<dyn Fn(String) -> Result<String, String> + Send + Sync>,
    pub run_computer_use: Arc<RunComputerUseActor>,
}

impl Actors {
    pub fn live(api_base_url: String, store: Arc<std::sync::Mutex<ConversationStorage>>) -> Self {
        let search_base_url = api_base_url.clone();
        let computer_use_base_url = api_base_url.clone();
        Self {
            request_permission: Arc::new(|| Ok(())),
            create_session: Arc::new(move |pending| create_relay_session(&api_base_url, &pending)),
            connect: Arc::new(relay::connect),
            start_audio: Arc::new(audio::start),
            save_conversation: Arc::new(move |record| {
                store
                    .lock()
                    .map_err(|_| "The local conversation store is unavailable.".to_string())?
                    .save(&record)
            }),
            start_visual: Arc::new(visual::start),
            search: Arc::new(move |query| native_search(&search_base_url, &query)),
            run_computer_use: Arc::new(move |goal, inputs, confirm| {
                let actors =
                    crate::routes::computer_use::live_actors(computer_use_base_url.clone())?;
                let mut request = ComputerUseRequest::new(goal);
                request.inputs = inputs.into_iter().collect();
                crate::routes::computer_use::run(request, &actors, confirm)
            }),
        }
    }
}

fn create_relay_session(
    api_base_url: &str,
    pending: &PendingConversation,
) -> Result<LiveSession, String> {
    let request =
        UserTransitionRequest::LiveSessionRequested(Box::new(LiveSessionRequestedRequest {
            r#type: live_session_requested_request::Type::LiveSessionRequested,
            payload: Box::new(LiveSessionRequest {
                sdp_offer: None,
                excluded_providers: Some(vec![
                    LiveProvider::AmazonNovaSonic,
                    LiveProvider::AzureGptLive,
                ]),
                context: pending.context.clone(),
                requires_video: Some(true),
            }),
        }));
    match perform_user_transition(api_base_url, &request)? {
        UserTransitionResponse::LiveSessionCreated(response) => {
            let session = *response.payload;
            let session_id = session.session_id;
            let provider = session.provider;
            let transport = match *session.transport {
                LiveTransport::RelayWebsocket(transport) => {
                    LiveTransportKind::RelayWebSocket { url: transport.url }
                }
                _ => LiveTransportKind::Unsupported,
            };
            if transport == LiveTransportKind::Unsupported {
                return Err(
                    "The live provider did not return a supported desktop transport.".to_string(),
                );
            }
            Ok(LiveSession {
                session_id,
                provider,
                transport,
            })
        }
        UserTransitionResponse::LiveSessionFailed(response) => Err(response.payload.error.message),
        _ => Err("The Agent Please service returned an unexpected live response.".to_string()),
    }
}

pub struct LiveMachine {
    pub state: State,
    actors: Actors,
    sender: Sender<Event>,
    receiver: Receiver<Event>,
    connection: Option<ConnectionHandle>,
    audio: Option<AudioHandle>,
    visual: Option<VisualCaptureHandle>,
    computer_use_confirmations: HashMap<String, Sender<bool>>,
}

impl LiveMachine {
    pub fn new(actors: Actors) -> Self {
        let (sender, receiver) = std::sync::mpsc::channel();
        Self {
            state: State::Idle,
            actors,
            sender,
            receiver,
            connection: None,
            audio: None,
            visual: None,
            computer_use_confirmations: HashMap::new(),
        }
    }

    pub fn transition(state: &State, event: &Event) -> Transition {
        match (state, event) {
            (
                State::Idle | State::Ended { .. } | State::Failed { .. },
                Event::StartPrepared(pending),
            ) => Transition {
                state: State::RequestingPermission {
                    pending: pending.clone(),
                },
                effects: vec![Effect::RequestPermission {
                    run_id: pending.run_id.clone(),
                }],
            },
            (
                State::RequestingPermission { pending },
                Event::PermissionCompleted {
                    run_id,
                    result: Ok(()),
                },
            ) if run_id == &pending.run_id => Transition {
                state: State::CreatingSession {
                    pending: pending.clone(),
                },
                effects: vec![Effect::CreateSession {
                    pending: pending.clone(),
                }],
            },
            (
                State::RequestingPermission { pending },
                Event::PermissionCompleted {
                    run_id,
                    result: Err(message),
                },
            ) if run_id == &pending.run_id => Transition {
                state: State::Failed {
                    context: None,
                    message: message.clone(),
                    retryable: true,
                },
                effects: Vec::new(),
            },
            (State::CreatingSession { pending }, Event::SessionCreated { run_id, result })
                if run_id == &pending.run_id =>
            {
                match result {
                    Ok(session) => Transition {
                        state: State::Connecting {
                            context: LiveContext::new(pending.clone(), session.clone()),
                        },
                        effects: vec![Effect::Connect {
                            run_id: pending.run_id.clone(),
                            session: session.clone(),
                        }],
                    },
                    Err(message) => Transition {
                        state: State::Failed {
                            context: None,
                            message: message.clone(),
                            retryable: true,
                        },
                        effects: Vec::new(),
                    },
                }
            }
            (State::Connecting { context }, Event::ConnectionEstablished { run_id, result })
                if run_id == &context.run_id =>
            {
                match result {
                    Ok(_) => Transition {
                        state: state.clone(),
                        effects: Vec::new(),
                    },
                    Err(message) => Transition {
                        state: State::Failed {
                            context: Some(context.clone()),
                            message: message.clone(),
                            retryable: true,
                        },
                        effects: vec![Effect::Disconnect],
                    },
                }
            }
            (State::Connecting { context }, Event::TransportOpened { run_id })
                if run_id == &context.run_id =>
            {
                Transition {
                    state: State::Listening {
                        context: context.clone(),
                    },
                    effects: vec![Effect::StartAudio {
                        run_id: context.run_id.clone(),
                    }],
                }
            }
            (State::Connecting { context }, Event::TransportFailed { run_id, message })
                if run_id == &context.run_id =>
            {
                Transition {
                    state: State::Failed {
                        context: Some(context.clone()),
                        message: message.clone(),
                        retryable: true,
                    },
                    effects: vec![Effect::Disconnect],
                }
            }
            (State::Connecting { context }, Event::TransportClosed { run_id })
                if run_id == &context.run_id =>
            {
                Transition {
                    state: State::Ended {
                        context: context.clone(),
                        reason: None,
                    },
                    effects: vec![
                        Effect::Disconnect,
                        Effect::SaveConversation {
                            record: context.conversation_record(),
                        },
                    ],
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::AudioCaptured { run_id, data },
            ) if run_id == &context.run_id && !context.muted => Transition {
                state: state.clone(),
                effects: vec![Effect::SendAudio { data: data.clone() }],
            },
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::AudioStarted {
                    run_id,
                    result: Err(message),
                },
            ) if run_id == &context.run_id => Transition {
                state: State::Failed {
                    context: Some(context.clone()),
                    message: message.clone(),
                    retryable: true,
                },
                effects: vec![
                    Effect::StopAudio,
                    Effect::Disconnect,
                    Effect::SaveConversation {
                        record: context.conversation_record(),
                    },
                ],
            },
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::MuteToggled,
            ) => {
                let mut context = context.clone();
                context.muted = !context.muted;
                Transition {
                    state: match state {
                        State::Listening { .. } => State::Listening {
                            context: context.clone(),
                        },
                        State::Thinking { .. } => State::Thinking {
                            context: context.clone(),
                        },
                        State::Speaking { .. } => State::Speaking {
                            context: context.clone(),
                        },
                        _ => state.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::RelayFrame { run_id, data },
            ) if run_id == &context.run_id => relay_frame_transition(state, context, data),
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::TransportClosed { run_id },
            ) if run_id == &context.run_id => Transition {
                state: State::Ended {
                    context: context.clone(),
                    reason: None,
                },
                effects: vec![
                    Effect::StopAudio,
                    Effect::Disconnect,
                    Effect::SaveConversation {
                        record: context.conversation_record(),
                    },
                ],
            },
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::TransportFailed { run_id, message },
            ) if run_id == &context.run_id => Transition {
                state: State::Failed {
                    context: Some(context.clone()),
                    message: message.clone(),
                    retryable: true,
                },
                effects: vec![
                    Effect::StopAudio,
                    Effect::Disconnect,
                    Effect::SaveConversation {
                        record: context.conversation_record(),
                    },
                ],
            },
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::AudioFailed { run_id, message },
            ) if run_id == &context.run_id => Transition {
                state: State::Failed {
                    context: Some(context.clone()),
                    message: message.clone(),
                    retryable: true,
                },
                effects: vec![
                    Effect::StopAudio,
                    Effect::Disconnect,
                    Effect::SaveConversation {
                        record: context.conversation_record(),
                    },
                ],
            },
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::VisualStartRequested(kind),
            ) => {
                let mut context = context.clone();
                context.visual = VisualState::Starting(*kind);
                Transition {
                    state: match state {
                        State::Listening { .. } => State::Listening {
                            context: context.clone(),
                        },
                        State::Thinking { .. } => State::Thinking {
                            context: context.clone(),
                        },
                        State::Speaking { .. } => State::Speaking {
                            context: context.clone(),
                        },
                        _ => state.clone(),
                    },
                    effects: vec![Effect::StartVisual {
                        run_id: context.run_id.clone(),
                        kind: *kind,
                    }],
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::VisualCaptureStarted {
                    run_id,
                    kind,
                    result,
                },
            ) if run_id == &context.run_id => {
                let mut context = context.clone();
                context.visual = match result {
                    Ok(_) => VisualState::Active(*kind),
                    Err(message) => VisualState::Failed {
                        kind: *kind,
                        message: message.clone(),
                    },
                };
                Transition {
                    state: match state {
                        State::Listening { .. } => State::Listening {
                            context: context.clone(),
                        },
                        State::Thinking { .. } => State::Thinking {
                            context: context.clone(),
                        },
                        State::Speaking { .. } => State::Speaking {
                            context: context.clone(),
                        },
                        _ => state.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::VisualStopRequested,
            ) => {
                let mut context = context.clone();
                context.visual = VisualState::Off;
                Transition {
                    state: match state {
                        State::Listening { .. } => State::Listening {
                            context: context.clone(),
                        },
                        State::Thinking { .. } => State::Thinking {
                            context: context.clone(),
                        },
                        State::Speaking { .. } => State::Speaking {
                            context: context.clone(),
                        },
                        _ => state.clone(),
                    },
                    effects: vec![Effect::StopVisual],
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::VisualFrameCaptured {
                    run_id,
                    data,
                    mime_type,
                },
            ) if run_id == &context.run_id && matches!(context.visual, VisualState::Active(_)) => {
                Transition {
                    state: state.clone(),
                    effects: vec![Effect::SendVideo {
                        data: data.clone(),
                        mime_type: mime_type.clone(),
                    }],
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::SearchCompleted {
                    run_id,
                    call_id,
                    result,
                },
            ) if run_id == &context.run_id => {
                let response_json = match result {
                    Ok(results) => format!("{{\"status\":\"ok\",\"results\":{results}}}"),
                    Err(message) => json!({
                        "status": "error",
                        "error": message,
                    })
                    .to_string(),
                };
                Transition {
                    state: state.clone(),
                    effects: vec![Effect::SendToolResponse {
                        name: "web_search".to_string(),
                        call_id: call_id.clone(),
                        response_json,
                    }],
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::ComputerUseCompleted {
                    run_id,
                    call_id,
                    result,
                },
            ) if run_id == &context.run_id => {
                let mut context = context.clone();
                context.computer_use_confirmation = None;
                let next_state = match state {
                    State::Listening { .. } => State::Listening { context },
                    State::Thinking { .. } => State::Thinking { context },
                    State::Speaking { .. } => State::Speaking { context },
                    _ => state.clone(),
                };
                let response_json = match result {
                    Ok(message) => json!({ "status": "ok", "result": message }).to_string(),
                    Err(message) => json!({
                        "status": "error",
                        "error": message,
                    })
                    .to_string(),
                };
                Transition {
                    state: next_state,
                    effects: vec![Effect::SendToolResponse {
                        name: "computer_use".to_string(),
                        call_id: call_id.clone(),
                        response_json,
                    }],
                }
            }
            (
                State::Thinking { context },
                Event::ComputerUseConfirmationRequested {
                    run_id,
                    confirmation,
                    ..
                },
            ) if run_id == &context.run_id => {
                let mut context = context.clone();
                context.computer_use_confirmation = Some(confirmation.clone());
                Transition {
                    state: State::Thinking { context },
                    effects: Vec::new(),
                }
            }
            (
                State::Thinking { context },
                Event::ComputerUseConfirmationResolved {
                    run_id,
                    confirmation_id,
                    ..
                },
            ) if run_id == &context.run_id
                && context
                    .computer_use_confirmation
                    .as_ref()
                    .is_some_and(|confirmation| &confirmation.id == confirmation_id) =>
            {
                let mut context = context.clone();
                context.computer_use_confirmation = None;
                Transition {
                    state: State::Thinking { context },
                    effects: Vec::new(),
                }
            }
            (
                State::Listening { context }
                | State::Thinking { context }
                | State::Speaking { context },
                Event::EndRequested,
            ) => Transition {
                state: State::Ended {
                    context: context.clone(),
                    reason: Some("Ended by user".to_string()),
                },
                effects: vec![
                    Effect::StopAudio,
                    Effect::StopVisual,
                    Effect::Disconnect,
                    Effect::SaveConversation {
                        record: context.conversation_record(),
                    },
                ],
            },
            _ => Transition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }

    fn prepare_event(&self, event: Event) -> Event {
        match event {
            Event::StartRequested { user_id, context } => {
                let now = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_millis() as i64;
                Event::StartPrepared(PendingConversation {
                    run_id: Uuid::new_v4().to_string(),
                    conversation_id: Uuid::new_v4().to_string(),
                    user_id,
                    context,
                    started_at: now,
                })
            }
            event => event,
        }
    }

    pub fn apply(&mut self, event: Event) -> Vec<Effect> {
        let event = self.prepare_event(event);
        match &event {
            Event::ComputerUseConfirmationRequested {
                confirmation,
                responder,
                ..
            } => {
                self.computer_use_confirmations
                    .insert(confirmation.id.clone(), responder.clone());
            }
            Event::ComputerUseConfirmationResolved {
                confirmation_id,
                approved,
                ..
            } => {
                if let Some(responder) = self.computer_use_confirmations.remove(confirmation_id) {
                    let _ = responder.send(*approved);
                }
            }
            Event::EndRequested => {
                for (_, responder) in self.computer_use_confirmations.drain() {
                    let _ = responder.send(false);
                }
            }
            _ => {}
        }
        let run_id = event_run_id(&event);
        if let Some(run_id) = &run_id
            && self.current_run_id().as_ref() == Some(run_id)
        {
            match &event {
                Event::ConnectionEstablished {
                    result: Ok(handle), ..
                } => self.connection = Some(handle.clone()),
                Event::AudioStarted {
                    result: Ok(handle), ..
                } => self.audio = Some(handle.clone()),
                Event::VisualCaptureStarted {
                    result: Ok(handle), ..
                } => self.visual = Some(handle.clone()),
                _ => {}
            }
        }
        let transition = Self::transition(&self.state, &event);
        self.state = transition.state;
        transition.effects
    }

    pub fn actors(&self) -> &Actors {
        &self.actors
    }

    pub fn send(&mut self, event: Event) {
        for effect in self.apply(event) {
            self.run_effect(effect);
        }
    }

    pub fn drain_events(&mut self) {
        while let Ok(event) = self.receiver.try_recv() {
            self.send(event);
        }
    }

    pub fn current_run_id(&self) -> Option<String> {
        match &self.state {
            State::RequestingPermission { pending } | State::CreatingSession { pending } => {
                Some(pending.run_id.clone())
            }
            State::Connecting { context }
            | State::Listening { context }
            | State::Thinking { context }
            | State::Speaking { context }
            | State::Ended { context, .. } => Some(context.run_id.clone()),
            State::Failed {
                context: Some(context),
                ..
            } => Some(context.run_id.clone()),
            _ => None,
        }
    }

    pub fn execute_effect(&mut self, effect: Effect) {
        self.run_effect(effect);
    }

    fn run_effect(&mut self, effect: Effect) {
        let sender = self.sender.clone();
        match effect {
            Effect::RequestPermission { run_id } => {
                let request_permission = Arc::clone(&self.actors.request_permission);
                thread::spawn(move || {
                    let _ = sender.send(Event::PermissionCompleted {
                        run_id,
                        result: request_permission(),
                    });
                });
            }
            Effect::CreateSession { pending } => {
                let create_session = Arc::clone(&self.actors.create_session);
                let run_id = pending.run_id.clone();
                thread::spawn(move || {
                    let _ = sender.send(Event::SessionCreated {
                        run_id,
                        result: create_session(pending),
                    });
                });
            }
            Effect::Connect { run_id, session } => {
                let connect = Arc::clone(&self.actors.connect);
                let connect_sender = sender.clone();
                thread::spawn(move || {
                    let result = connect(session, connect_sender, run_id.clone());
                    let _ = sender.send(Event::ConnectionEstablished { run_id, result });
                });
            }
            Effect::StartAudio { run_id } => {
                let start_audio = Arc::clone(&self.actors.start_audio);
                thread::spawn(move || {
                    let audio_sender = sender.clone();
                    let _ = sender.send(Event::AudioStarted {
                        run_id: run_id.clone(),
                        result: start_audio(audio_sender, run_id),
                    });
                });
            }
            Effect::SendAudio { data } => {
                if let Some(connection) = &self.connection {
                    let _ = (connection.send_audio)(data);
                }
            }
            Effect::PlayAudio { data } => {
                if let Some(audio) = &self.audio {
                    (audio.play)(data);
                }
            }
            Effect::FlushAudio => {
                if let Some(audio) = &self.audio {
                    (audio.flush)();
                }
            }
            Effect::StopAudio => {
                if let Some(audio) = self.audio.take() {
                    (audio.stop)();
                }
            }
            Effect::Disconnect => {
                if let Some(connection) = self.connection.take() {
                    (connection.close)();
                }
            }
            Effect::SaveConversation { record } => {
                let save_conversation = Arc::clone(&self.actors.save_conversation);
                thread::spawn(move || {
                    let _ = save_conversation(record);
                });
            }
            Effect::SendVideo { data, mime_type } => {
                if let Some(connection) = &self.connection {
                    let _ = (connection.send_video)(data, mime_type);
                }
            }
            Effect::StartVisual { run_id, kind } => {
                let start_visual = Arc::clone(&self.actors.start_visual);
                thread::spawn(move || {
                    let visual_sender = sender.clone();
                    let _ = sender.send(Event::VisualCaptureStarted {
                        run_id: run_id.clone(),
                        kind,
                        result: start_visual(kind, visual_sender, run_id),
                    });
                });
            }
            Effect::StopVisual => {
                if let Some(visual) = self.visual.take() {
                    (visual.stop)();
                }
            }
            Effect::SendToolResponse {
                name,
                call_id,
                response_json,
            } => {
                if let Some(connection) = &self.connection {
                    let _ = (connection.send_tool_response)(name, call_id, response_json);
                }
            }
            Effect::RunSearch {
                run_id,
                call_id,
                query,
            } => {
                let search = Arc::clone(&self.actors.search);
                thread::spawn(move || {
                    let _ = sender.send(Event::SearchCompleted {
                        run_id,
                        call_id,
                        result: search(query),
                    });
                });
            }
            Effect::RunComputerUse {
                run_id,
                call_id,
                goal,
                inputs,
            } => {
                let run_computer_use = Arc::clone(&self.actors.run_computer_use);
                let computer_use_sender = sender.clone();
                thread::spawn(move || {
                    let confirmation_sender = computer_use_sender.clone();
                    let confirmation_run_id = run_id.clone();
                    let confirmation_call_id = call_id.clone();
                    let confirm: ConfirmAction = Arc::new(move |risk, goal| {
                        let (responder, receiver) = std::sync::mpsc::channel();
                        let confirmation = PendingComputerUseConfirmation {
                            id: Uuid::new_v4().to_string(),
                            call_id: confirmation_call_id.clone(),
                            goal,
                            risk: risk.label().to_string(),
                        };
                        let _ = confirmation_sender.send(Event::ComputerUseConfirmationRequested {
                            run_id: confirmation_run_id.clone(),
                            confirmation,
                            responder,
                        });
                        receiver.recv().unwrap_or(false)
                    });
                    let result = run_computer_use(goal, inputs, confirm);
                    let _ = computer_use_sender.send(Event::ComputerUseCompleted {
                        run_id,
                        call_id,
                        result,
                    });
                });
            }
        }
    }
}

pub fn continuation_context(context: &LiveContext) -> String {
    let transcript = context
        .transcript
        .iter()
        .filter(|message| message.role != "tool")
        .rev()
        .take(20)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .map(|message| {
            let speaker = match message.role.as_str() {
                "user" => "You",
                "assistant" => "Agent P",
                _ => "System",
            };
            format!("{speaker}: {}", message.text)
        })
        .collect::<Vec<_>>()
        .join("\n");
    let context = format!(
        "Continue from this earlier conversation. Do not acknowledge or repeat this context unless the user asks; wait for the user's next message.\n\n{transcript}"
    );
    context
        .chars()
        .rev()
        .take(12_000)
        .collect::<String>()
        .chars()
        .rev()
        .collect()
}

fn event_run_id(event: &Event) -> Option<String> {
    match event {
        Event::StartPrepared(pending) => Some(pending.run_id.clone()),
        Event::PermissionCompleted { run_id, .. }
        | Event::SessionCreated { run_id, .. }
        | Event::ConnectionEstablished { run_id, .. }
        | Event::TransportOpened { run_id }
        | Event::TransportClosed { run_id }
        | Event::TransportFailed { run_id, .. }
        | Event::RelayFrame { run_id, .. }
        | Event::AudioStarted { run_id, .. }
        | Event::AudioCaptured { run_id, .. }
        | Event::AudioFailed { run_id, .. }
        | Event::VisualCaptureStarted { run_id, .. }
        | Event::VisualFrameCaptured { run_id, .. }
        | Event::SearchCompleted { run_id, .. }
        | Event::ComputerUseCompleted { run_id, .. }
        | Event::ComputerUseConfirmationRequested { run_id, .. }
        | Event::ComputerUseConfirmationResolved { run_id, .. } => Some(run_id.clone()),
        _ => None,
    }
}

fn relay_frame_transition(state: &State, context: &LiveContext, data: &[u8]) -> Transition {
    let value: Value = match serde_json::from_slice(data) {
        Ok(value) => value,
        Err(_) => {
            return Transition {
                state: State::Failed {
                    context: Some(context.clone()),
                    message: "The live relay sent invalid JSON.".to_string(),
                    retryable: false,
                },
                effects: vec![Effect::StopAudio, Effect::Disconnect],
            };
        }
    };
    let message_type = value
        .get("type")
        .and_then(Value::as_str)
        .unwrap_or_default();
    match message_type {
        "audio" => {
            let Some(encoded) = value.get("audio").and_then(Value::as_str) else {
                return Transition {
                    state: State::Failed {
                        context: Some(context.clone()),
                        message: "The relay audio event had no valid audio.".to_string(),
                        retryable: false,
                    },
                    effects: vec![Effect::StopAudio, Effect::Disconnect],
                };
            };
            match BASE64.decode(encoded) {
                Ok(audio) => Transition {
                    state: State::Speaking {
                        context: context.clone(),
                    },
                    effects: vec![Effect::PlayAudio { data: audio }],
                },
                Err(_) => Transition {
                    state: State::Failed {
                        context: Some(context.clone()),
                        message: "The relay audio event had invalid audio.".to_string(),
                        retryable: false,
                    },
                    effects: vec![Effect::StopAudio, Effect::Disconnect],
                },
            }
        }
        "transcript" => {
            let role = value
                .get("role")
                .and_then(Value::as_str)
                .unwrap_or("system")
                .to_lowercase();
            let text = value
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            let id = value
                .get("id")
                .and_then(Value::as_str)
                .map(str::to_string)
                .unwrap_or_else(|| Uuid::new_v4().to_string());
            let timestamp = value
                .get("timestamp")
                .and_then(Value::as_i64)
                .unwrap_or_else(|| {
                    SystemTime::now()
                        .duration_since(UNIX_EPOCH)
                        .unwrap_or_default()
                        .as_millis() as i64
                });
            let mut context = context.clone();
            if !text.is_empty() {
                context.transcript.push(TranscriptMessage {
                    id,
                    role: role.clone(),
                    text,
                    timestamp,
                });
            }
            let next_state = match role.as_str() {
                "assistant" => State::Speaking { context },
                "user" => State::Listening { context },
                _ => match state {
                    State::Listening { .. } => State::Listening { context },
                    State::Thinking { .. } => State::Thinking { context },
                    State::Speaking { .. } => State::Speaking { context },
                    _ => state.clone(),
                },
            };
            Transition {
                state: next_state,
                effects: Vec::new(),
            }
        }
        "turn_complete" => Transition {
            state: State::Listening {
                context: context.clone(),
            },
            effects: vec![Effect::FlushAudio],
        },
        "tool_call" => {
            let name = value
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or_default();
            let call_id = value
                .get("callId")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            if name == "web_search" {
                let query = value
                    .get("arguments")
                    .and_then(|arguments| arguments.get("query"))
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_string();
                if query.trim().is_empty() {
                    Transition {
                        state: state.clone(),
                        effects: vec![Effect::SendToolResponse {
                            name: name.to_string(),
                            call_id,
                            response_json: json!({
                                "status": "error",
                                "error": "web_search requires a non-empty query.",
                            })
                            .to_string(),
                        }],
                    }
                } else {
                    Transition {
                        state: State::Thinking {
                            context: context.clone(),
                        },
                        effects: vec![Effect::RunSearch {
                            run_id: context.run_id.clone(),
                            call_id,
                            query,
                        }],
                    }
                }
            } else if name == "computer_use" {
                let arguments = value.get("arguments");
                let goal = arguments
                    .and_then(|arguments| arguments.get("goal"))
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_string();
                let inputs = arguments
                    .and_then(|arguments| arguments.get("inputs"))
                    .and_then(Value::as_object)
                    .map(|inputs| {
                        inputs
                            .iter()
                            .filter_map(|(key, value)| {
                                value.as_str().map(|value| (key.clone(), value.to_string()))
                            })
                            .collect::<BTreeMap<_, _>>()
                    })
                    .unwrap_or_default();
                if goal.trim().is_empty() {
                    Transition {
                        state: state.clone(),
                        effects: vec![Effect::SendToolResponse {
                            name: name.to_string(),
                            call_id,
                            response_json: json!({
                                "status": "error",
                                "error": "computer_use requires a non-empty goal.",
                            })
                            .to_string(),
                        }],
                    }
                } else {
                    Transition {
                        state: State::Thinking {
                            context: context.clone(),
                        },
                        effects: vec![Effect::RunComputerUse {
                            run_id: context.run_id.clone(),
                            call_id,
                            goal,
                            inputs,
                        }],
                    }
                }
            } else {
                Transition {
                    state: state.clone(),
                    effects: vec![Effect::SendToolResponse {
                        name: name.to_string(),
                        call_id,
                        response_json: json!({
                            "status": "error",
                            "error": format!("The {name} tool is not available on this desktop yet."),
                        })
                        .to_string(),
                    }],
                }
            }
        }
        "session_ended" => Transition {
            state: State::Ended {
                context: context.clone(),
                reason: value
                    .get("reason")
                    .and_then(Value::as_str)
                    .map(str::to_string),
            },
            effects: vec![
                Effect::StopAudio,
                Effect::Disconnect,
                Effect::SaveConversation {
                    record: context.conversation_record(),
                },
            ],
        },
        "error" => {
            let error = value.get("error").unwrap_or(&value);
            let message = error
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("The live provider returned an error.")
                .to_string();
            let retryable = error
                .get("retryable")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            Transition {
                state: State::Failed {
                    context: Some(context.clone()),
                    message,
                    retryable,
                },
                effects: vec![
                    Effect::StopAudio,
                    Effect::Disconnect,
                    Effect::SaveConversation {
                        record: context.conversation_record(),
                    },
                ],
            }
        }
        _ => Transition {
            state: state.clone(),
            effects: Vec::new(),
        },
    }
}

fn native_search(_api_base_url: &str, query: &str) -> Result<String, String> {
    let encoded = url::form_urlencoded::byte_serialize(query.as_bytes()).collect::<String>();
    let mut last_error = "Web search could not retrieve results.".to_string();
    for (engine, url, selector, title_selector, snippet_selector) in [
        (
            "Bing",
            format!("https://www.bing.com/search?q={encoded}"),
            "li.b_algo",
            "h2 a",
            ".b_caption p",
        ),
        (
            "DuckDuckGo",
            format!("https://html.duckduckgo.com/html/?q={encoded}"),
            ".result",
            ".result__a",
            ".result__snippet",
        ),
    ] {
        let mut response = match ureq::get(&url).header("User-Agent", "Mozilla/5.0").call() {
            Ok(response) => response,
            Err(error) => {
                last_error = format!("{engine} could not load results: {error}");
                continue;
            }
        };
        let html = match response.body_mut().read_to_string() {
            Ok(html) => html,
            Err(error) => {
                last_error = format!("{engine} returned unreadable results: {error}");
                continue;
            }
        };
        let document = scraper::Html::parse_document(&html);
        let result_selector = match scraper::Selector::parse(selector) {
            Ok(selector) => selector,
            Err(_) => continue,
        };
        let title_selector = match scraper::Selector::parse(title_selector) {
            Ok(selector) => selector,
            Err(_) => continue,
        };
        let snippet_selector = match scraper::Selector::parse(snippet_selector) {
            Ok(selector) => selector,
            Err(_) => continue,
        };
        let results = document
            .select(&result_selector)
            .filter_map(|result| {
                let link = result.select(&title_selector).next()?;
                let title = link.text().collect::<String>().trim().to_string();
                let url = link.value().attr("href")?.to_string();
                if title.is_empty() || url.is_empty() {
                    return None;
                }
                let snippet = result
                    .select(&snippet_selector)
                    .next()
                    .map(|element| element.text().collect::<String>())
                    .unwrap_or_default();
                Some(json!({ "title": title, "url": url, "snippet": snippet }))
            })
            .take(5)
            .collect::<Vec<_>>();
        if !results.is_empty() {
            return Ok(Value::Array(results).to_string());
        }
        last_error = format!("{engine} did not return readable search results.");
    }
    Err(last_error)
}

mod relay {
    use super::*;

    pub fn connect(
        session: LiveSession,
        sender: Sender<Event>,
        run_id: String,
    ) -> Result<ConnectionHandle, String> {
        let LiveTransportKind::RelayWebSocket { url } = session.transport else {
            return Err("The live session transport is not supported.".to_string());
        };
        let (outgoing_sender, mut outgoing_receiver) =
            tokio::sync::mpsc::unbounded_channel::<OutgoingMessage>();
        let reader_sender = sender.clone();
        let reader_run_id = run_id.clone();
        thread::spawn(move || {
            let runtime = match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(runtime) => runtime,
                Err(error) => {
                    let _ = reader_sender.send(Event::TransportFailed {
                        run_id: reader_run_id,
                        message: format!("Couldn't start the live relay runtime: {error}"),
                    });
                    return;
                }
            };
            runtime.block_on(async move {
                use futures_util::{SinkExt, StreamExt};
                use tokio_tungstenite::tungstenite::Message;
                use tokio_tungstenite::tungstenite::client::IntoClientRequest;
                use tokio_tungstenite::tungstenite::http::HeaderValue;

                let mut request = match url.into_client_request() {
                    Ok(request) => request,
                    Err(error) => {
                        let _ = reader_sender.send(Event::TransportFailed {
                            run_id: reader_run_id.clone(),
                            message: format!("Couldn't build the live relay request: {error}"),
                        });
                        return;
                    }
                };
                request.headers_mut().insert(
                    "x-agent-please-live-capabilities",
                    HeaderValue::from_static("computer_use"),
                );
                let connection = tokio_tungstenite::connect_async(request).await;
                let (socket, _) = match connection {
                    Ok(connection) => connection,
                    Err(error) => {
                        let _ = reader_sender.send(Event::TransportFailed {
                            run_id: reader_run_id.clone(),
                            message: format!("Couldn't connect to the live relay: {error}"),
                        });
                        return;
                    }
                };
                let _ = reader_sender.send(Event::TransportOpened {
                    run_id: reader_run_id.clone(),
                });
                let (mut writer, mut reader) = socket.split();
                loop {
                    tokio::select! {
                        incoming = reader.next() => {
                            match incoming {
                                Some(Ok(Message::Text(text))) => {
                                    let _ = reader_sender.send(Event::RelayFrame {
                                        run_id: reader_run_id.clone(),
                                        data: text.as_bytes().to_vec(),
                                    });
                                }
                                Some(Ok(Message::Binary(data))) => {
                                    let _ = reader_sender.send(Event::RelayFrame {
                                        run_id: reader_run_id.clone(),
                                        data: data.to_vec(),
                                    });
                                }
                                Some(Ok(Message::Close(_))) | None => {
                                    let _ = reader_sender.send(Event::TransportClosed {
                                        run_id: reader_run_id.clone(),
                                    });
                                    break;
                                }
                                Some(Ok(_)) => {}
                                Some(Err(error)) => {
                                    let _ = reader_sender.send(Event::TransportFailed {
                                        run_id: reader_run_id.clone(),
                                        message: format!("The live relay connection failed: {error}"),
                                    });
                                    break;
                                }
                            }
                        }
                        outgoing = outgoing_receiver.recv() => {
                            match outgoing {
                                Some(OutgoingMessage::Text(text)) => {
                                    if writer.send(Message::Text(text.into())).await.is_err() {
                                        break;
                                    }
                                }
                                Some(OutgoingMessage::Close) | None => {
                                    let _ = writer.send(Message::Close(None)).await;
                                    break;
                                }
                            }
                        }
                    }
                }
            });
        });
        let send_audio_sender = outgoing_sender.clone();
        let send_video_sender = outgoing_sender.clone();
        let send_tool_sender = outgoing_sender.clone();
        Ok(ConnectionHandle {
            send_audio: Arc::new(move |data| {
                send_audio_sender
                    .send(OutgoingMessage::Text(
                        json!({
                            "type": "input_audio",
                            "audio": BASE64.encode(data),
                        })
                        .to_string(),
                    ))
                    .map_err(|_| "The live relay connection is closed.".to_string())
            }),
            send_video: Arc::new(move |data, mime_type| {
                send_video_sender
                    .send(OutgoingMessage::Text(
                        json!({
                            "type": "input_video",
                            "video": BASE64.encode(data),
                            "mimeType": mime_type,
                        })
                        .to_string(),
                    ))
                    .map_err(|_| "The live relay connection is closed.".to_string())
            }),
            send_tool_response: Arc::new(move |name, call_id, response_json| {
                let response: Value = serde_json::from_str(&response_json)
                    .unwrap_or_else(|_| json!({ "status": "error" }));
                send_tool_sender
                    .send(OutgoingMessage::Text(
                        json!({
                            "type": "tool_response",
                            "name": name,
                            "callId": call_id,
                            "response": response,
                        })
                        .to_string(),
                    ))
                    .map_err(|_| "The live relay connection is closed.".to_string())
            }),
            close: Arc::new(move || {
                let _ = outgoing_sender.send(OutgoingMessage::Close);
            }),
        })
    }

    enum OutgoingMessage {
        Text(String),
        Close,
    }
}

mod audio {
    use super::*;
    use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};

    pub fn start(sender: Sender<Event>, run_id: String) -> Result<AudioHandle, String> {
        let host = cpal::default_host();
        let input_device = host
            .default_input_device()
            .ok_or_else(|| "No microphone is available.".to_string())?;
        let output_device = host
            .default_output_device()
            .ok_or_else(|| "No speaker is available.".to_string())?;
        let input_config = input_device
            .default_input_config()
            .map_err(|error| format!("Couldn't read the microphone format: {error}"))?;
        let output_config = output_device
            .default_output_config()
            .map_err(|error| format!("Couldn't read the speaker format: {error}"))?;
        let input_sample_rate = input_config.sample_rate();
        let input_channels = input_config.channels() as usize;
        let output_sample_rate = output_config.sample_rate();
        let output_channels = output_config.channels() as usize;
        let input_stream_config: cpal::StreamConfig = input_config.into();
        let output_stream_config: cpal::StreamConfig = output_config.into();
        let playback_queue = Arc::new(std::sync::Mutex::new(
            std::collections::VecDeque::<f32>::new(),
        ));
        let capture_sender = sender.clone();
        let capture_run_id = run_id.clone();
        let input_stream = input_device
            .build_input_stream(
                input_stream_config,
                move |data: &[f32], _| {
                    let samples =
                        convert_input_samples(data, input_channels, input_sample_rate, 24_000);
                    if !samples.is_empty() {
                        let _ = capture_sender.send(Event::AudioCaptured {
                            run_id: capture_run_id.clone(),
                            data: f32_to_i16_bytes(&samples),
                        });
                    }
                },
                move |error| {
                    let _ = sender.send(Event::AudioFailed {
                        run_id: run_id.clone(),
                        message: format!("The microphone stream failed: {error}"),
                    });
                },
                None,
            )
            .map_err(|error| format!("Couldn't open the microphone: {error}"))?;
        let output_queue = Arc::clone(&playback_queue);
        let output_stream = output_device
            .build_output_stream(
                output_stream_config,
                move |data: &mut [f32], _| {
                    if let Ok(mut queue) = output_queue.lock() {
                        for sample in data {
                            *sample = queue.pop_front().unwrap_or(0.0);
                        }
                    }
                },
                move |error| {
                    eprintln!("The speaker stream failed: {error}");
                },
                None,
            )
            .map_err(|error| format!("Couldn't open the speaker: {error}"))?;
        input_stream
            .play()
            .map_err(|error| format!("Couldn't start the microphone: {error}"))?;
        output_stream
            .play()
            .map_err(|error| format!("Couldn't start the speaker: {error}"))?;
        let input_stream = Arc::new(std::sync::Mutex::new(Some(input_stream)));
        let output_stream = Arc::new(std::sync::Mutex::new(Some(output_stream)));
        let capture_stream = Arc::clone(&input_stream);
        let play_queue = Arc::clone(&playback_queue);
        Ok(AudioHandle {
            stop_capture: Arc::new(move || {
                if let Ok(mut stream) = capture_stream.lock() {
                    let _ = stream.take();
                }
            }),
            play: Arc::new(move |data| {
                let samples = decode_i16_samples(&data);
                let resampled = resample_mono(&samples, 24_000, output_sample_rate);
                if let Ok(mut queue) = play_queue.lock() {
                    for sample in resampled {
                        for _ in 0..output_channels {
                            queue.push_back(sample);
                        }
                    }
                }
            }),
            flush: Arc::new(move || {
                if let Ok(mut queue) = playback_queue.lock() {
                    queue.clear();
                }
            }),
            stop: Arc::new(move || {
                if let Ok(mut stream) = input_stream.lock() {
                    let _ = stream.take();
                }
                if let Ok(mut stream) = output_stream.lock() {
                    let _ = stream.take();
                }
            }),
        })
    }

    fn convert_input_samples(
        data: &[f32],
        channels: usize,
        input_rate: u32,
        output_rate: u32,
    ) -> Vec<f32> {
        if channels == 0 {
            return Vec::new();
        }
        let mono = data
            .chunks(channels)
            .map(|frame| frame.iter().sum::<f32>() / channels as f32)
            .collect::<Vec<_>>();
        resample_mono(&mono, input_rate, output_rate)
    }

    fn resample_mono(samples: &[f32], input_rate: u32, output_rate: u32) -> Vec<f32> {
        if samples.is_empty() || input_rate == output_rate || input_rate == 0 {
            return samples.to_vec();
        }
        let output_len = ((samples.len() as u64 * output_rate as u64) / input_rate as u64) as usize;
        (0..output_len)
            .map(|index| {
                let position = index as f64 * input_rate as f64 / output_rate as f64;
                let lower = position.floor() as usize;
                let upper = (lower + 1).min(samples.len() - 1);
                let fraction = (position - lower as f64) as f32;
                samples[lower] * (1.0 - fraction) + samples[upper] * fraction
            })
            .collect()
    }

    fn decode_i16_samples(data: &[u8]) -> Vec<f32> {
        let (chunks, _) = data.as_chunks::<2>();
        chunks
            .iter()
            .map(|bytes| i16::from_le_bytes(*bytes) as f32 / 32_768.0)
            .collect()
    }

    fn f32_to_i16_bytes(samples: &[f32]) -> Vec<u8> {
        samples
            .iter()
            .flat_map(|sample| {
                let sample = (sample.clamp(-1.0, 1.0) * 32_767.0) as i16;
                sample.to_le_bytes()
            })
            .collect()
    }
}

mod visual {
    use super::*;

    pub fn start(
        kind: VisualKind,
        sender: Sender<Event>,
        run_id: String,
    ) -> Result<VisualCaptureHandle, String> {
        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let stop_flag = Arc::clone(&stop);
        match kind {
            VisualKind::Screen => {
                let monitor = xcap::Monitor::all()
                    .map_err(|error| format!("Couldn't list displays: {error}"))?
                    .into_iter()
                    .find(|monitor| monitor.is_primary().unwrap_or(false))
                    .or_else(|| {
                        xcap::Monitor::all()
                            .ok()
                            .and_then(|monitors| monitors.into_iter().next())
                    })
                    .ok_or_else(|| "No display is available for screen sharing.".to_string())?;
                std::thread::spawn(move || {
                    while !stop_flag.load(std::sync::atomic::Ordering::Relaxed) {
                        match monitor.capture_image() {
                            Ok(image) => {
                                if let Ok(data) =
                                    encode_rgba(image.width(), image.height(), image.as_raw())
                                {
                                    let _ = sender.send(Event::VisualFrameCaptured {
                                        run_id: run_id.clone(),
                                        data,
                                        mime_type: "image/jpeg".to_string(),
                                    });
                                }
                            }
                            Err(error) => {
                                let _ = sender.send(Event::VisualCaptureStarted {
                                    run_id: run_id.clone(),
                                    kind,
                                    result: Err(format!("Screen capture failed: {error}")),
                                });
                                break;
                            }
                        }
                        std::thread::sleep(std::time::Duration::from_secs(1));
                    }
                });
            }
            VisualKind::Camera => {
                use nokhwa::Camera;
                use nokhwa::pixel_format::RgbFormat;
                use nokhwa::utils::{CameraIndex, RequestedFormat, RequestedFormatType};

                std::thread::spawn(move || {
                    let mut camera = match Camera::new(
                        CameraIndex::Index(0),
                        RequestedFormat::new::<RgbFormat>(
                            RequestedFormatType::AbsoluteHighestFrameRate,
                        ),
                    ) {
                        Ok(camera) => camera,
                        Err(error) => {
                            let _ = sender.send(Event::VisualCaptureStarted {
                                run_id: run_id.clone(),
                                kind,
                                result: Err(format!("Couldn't open the camera: {error}")),
                            });
                            return;
                        }
                    };
                    if let Err(error) = camera.open_stream() {
                        let _ = sender.send(Event::VisualCaptureStarted {
                            run_id: run_id.clone(),
                            kind,
                            result: Err(format!("Couldn't start the camera: {error}")),
                        });
                        return;
                    }
                    while !stop_flag.load(std::sync::atomic::Ordering::Relaxed) {
                        match camera.frame() {
                            Ok(frame) => {
                                if let Ok(image) = frame.decode_image::<RgbFormat>()
                                    && let Ok(data) =
                                        encode_rgb(image.width(), image.height(), image.as_raw())
                                {
                                    let _ = sender.send(Event::VisualFrameCaptured {
                                        run_id: run_id.clone(),
                                        data,
                                        mime_type: "image/jpeg".to_string(),
                                    });
                                }
                            }
                            Err(error) => {
                                let _ = sender.send(Event::VisualCaptureStarted {
                                    run_id: run_id.clone(),
                                    kind,
                                    result: Err(format!("Camera capture failed: {error}")),
                                });
                                break;
                            }
                        }
                        std::thread::sleep(std::time::Duration::from_secs(1));
                    }
                });
            }
        }
        Ok(VisualCaptureHandle {
            kind,
            stop: Arc::new(move || {
                stop.store(true, std::sync::atomic::Ordering::Relaxed);
            }),
        })
    }

    fn encode_rgba(width: u32, height: u32, bytes: &[u8]) -> Result<Vec<u8>, String> {
        let mut rgb = Vec::with_capacity((width * height * 3) as usize);
        let (pixels, _) = bytes.as_chunks::<4>();
        for pixel in pixels {
            rgb.extend_from_slice(&pixel[..3]);
        }
        encode_rgb(width, height, &rgb)
    }

    fn encode_rgb(width: u32, height: u32, bytes: &[u8]) -> Result<Vec<u8>, String> {
        let mut output = Vec::new();
        let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut output, 70);
        encoder
            .encode(bytes, width, height, image::ExtendedColorType::Rgb8)
            .map_err(|error| format!("Couldn't encode the visual frame: {error}"))?;
        Ok(output)
    }
}

#[cfg(test)]
#[path = "live_machine.test.rs"]
mod tests;
