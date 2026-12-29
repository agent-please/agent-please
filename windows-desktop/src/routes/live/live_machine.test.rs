use std::collections::BTreeMap;
use std::sync::Arc;

use super::{
    Effect, Event, LiveContext, LiveProvider, LiveSession, LiveTransportKind, PendingConversation,
    State, TranscriptMessage, VisualKind,
};

fn pending() -> PendingConversation {
    PendingConversation {
        run_id: "run-1".to_string(),
        conversation_id: "conversation-1".to_string(),
        user_id: "user-1".to_string(),
        context: None,
        started_at: 1_000,
    }
}

fn session() -> LiveSession {
    LiveSession {
        session_id: "session-1".to_string(),
        provider: LiveProvider::VertexGemini,
        transport: LiveTransportKind::RelayWebSocket {
            url: "wss://relay.example.test".to_string(),
        },
    }
}

fn context() -> LiveContext {
    LiveContext {
        run_id: "run-1".to_string(),
        conversation_id: "conversation-1".to_string(),
        user_id: "user-1".to_string(),
        session: session(),
        started_at: 1_000,
        transcript: vec![TranscriptMessage {
            id: "message-1".to_string(),
            role: "user".to_string(),
            text: "Hello".to_string(),
            timestamp: 1_000,
        }],
        muted: false,
        visual: super::VisualState::Off,
        computer_use_confirmation: None,
    }
}

#[test]
fn start_requests_permission_then_creates_a_relay_session() {
    let transition = super::LiveMachine::transition(&State::Idle, &Event::StartPrepared(pending()));
    assert!(matches!(
        transition.state,
        State::RequestingPermission { .. }
    ));
    assert_eq!(
        transition.effects,
        vec![Effect::RequestPermission {
            run_id: "run-1".to_string()
        }]
    );

    let transition = super::LiveMachine::transition(
        &transition.state,
        &Event::PermissionCompleted {
            run_id: "run-1".to_string(),
            result: Ok(()),
        },
    );
    assert!(matches!(transition.state, State::CreatingSession { .. }));
    assert_eq!(
        transition.effects,
        vec![Effect::CreateSession { pending: pending() }]
    );

    let transition = super::LiveMachine::transition(
        &transition.state,
        &Event::SessionCreated {
            run_id: "run-1".to_string(),
            result: Ok(session()),
        },
    );
    assert!(matches!(transition.state, State::Connecting { .. }));
}

#[test]
fn transport_open_starts_audio_and_mute_drops_captured_audio() {
    let connecting = State::Connecting { context: context() };
    let transition = super::LiveMachine::transition(
        &connecting,
        &Event::TransportOpened {
            run_id: "run-1".to_string(),
        },
    );
    assert!(matches!(transition.state, State::Listening { .. }));
    assert_eq!(
        transition.effects,
        vec![Effect::StartAudio {
            run_id: "run-1".to_string()
        }]
    );

    let listening = transition.state;
    let transition = super::LiveMachine::transition(
        &listening,
        &Event::AudioCaptured {
            run_id: "run-1".to_string(),
            data: vec![1, 2],
        },
    );
    assert_eq!(
        transition.effects,
        vec![Effect::SendAudio { data: vec![1, 2] }]
    );

    let transition = super::LiveMachine::transition(&listening, &Event::MuteToggled);
    let muted = transition.state;
    assert!(matches!(
        muted,
        State::Listening { ref context } if context.muted
    ));
    let transition = super::LiveMachine::transition(
        &muted,
        &Event::AudioCaptured {
            run_id: "run-1".to_string(),
            data: vec![1, 2],
        },
    );
    assert!(transition.effects.is_empty());
}

#[test]
fn relay_audio_transcript_and_end_drive_the_live_state() {
    let listening = State::Listening { context: context() };
    let transition = super::LiveMachine::transition(
        &listening,
        &Event::RelayFrame {
            run_id: "run-1".to_string(),
            data: br#"{"type":"audio","audio":"AQID"}"#.to_vec(),
        },
    );
    assert!(matches!(transition.state, State::Speaking { .. }));
    assert_eq!(
        transition.effects,
        vec![Effect::PlayAudio {
            data: vec![1, 2, 3]
        }]
    );

    let transition = super::LiveMachine::transition(
        &listening,
        &Event::RelayFrame {
            run_id: "run-1".to_string(),
            data: br#"{"type":"transcript","role":"assistant","text":"Hi there"}"#.to_vec(),
        },
    );
    assert!(matches!(
        transition.state,
        State::Speaking { ref context } if context.transcript.len() == 2
    ));

    let transition = super::LiveMachine::transition(&transition.state, &Event::EndRequested);
    assert!(matches!(transition.state, State::Ended { .. }));
    assert!(
        transition
            .effects
            .iter()
            .any(|effect| matches!(effect, Effect::SaveConversation { .. }))
    );
}

#[test]
fn computer_use_tool_call_runs_and_returns_result() {
    let listening = State::Listening { context: context() };
    let tool_call = super::LiveMachine::transition(
        &listening,
        &Event::RelayFrame {
            run_id: "run-1".to_string(),
            data: serde_json::to_vec(&serde_json::json!({
                "type": "tool_call",
                "name": "computer_use",
                "callId": "call-1",
                "arguments": {
                    "goal": "search",
                    "inputs": { "query": "swift" }
                }
            }))
            .expect("tool call JSON"),
        },
    );
    assert!(matches!(tool_call.state, State::Thinking { .. }));
    assert_eq!(
        tool_call.effects,
        vec![Effect::RunComputerUse {
            run_id: "run-1".to_string(),
            call_id: "call-1".to_string(),
            goal: "search".to_string(),
            inputs: BTreeMap::from([("query".to_string(), "swift".to_string())]),
        }]
    );

    let confirmation = super::PendingComputerUseConfirmation {
        id: "confirmation-1".to_string(),
        call_id: "call-1".to_string(),
        goal: "search".to_string(),
        risk: "send".to_string(),
    };
    let (responder, _receiver) = std::sync::mpsc::channel();
    let requested = super::LiveMachine::transition(
        &tool_call.state,
        &Event::ComputerUseConfirmationRequested {
            run_id: "run-1".to_string(),
            confirmation: confirmation.clone(),
            responder,
        },
    );
    let State::Thinking { context } = &requested.state else {
        panic!("expected thinking state");
    };
    assert_eq!(
        context.computer_use_confirmation.as_ref(),
        Some(&confirmation)
    );

    let completed = super::LiveMachine::transition(
        &requested.state,
        &Event::ComputerUseCompleted {
            run_id: "run-1".to_string(),
            call_id: "call-1".to_string(),
            result: Ok("Opened".to_string()),
        },
    );
    let State::Thinking { context } = &completed.state else {
        panic!("expected thinking state");
    };
    assert!(context.computer_use_confirmation.is_none());
    assert!(matches!(
        completed.effects.as_slice(),
        [Effect::SendToolResponse { name, .. }] if name == "computer_use"
    ));
}

#[test]
fn visual_capture_starts_and_sends_frames_only_while_active() {
    let listening = State::Listening { context: context() };
    let transition = super::LiveMachine::transition(
        &listening,
        &Event::VisualStartRequested(VisualKind::Screen),
    );
    assert!(matches!(
        transition.state,
        State::Listening { ref context }
            if context.visual == super::VisualState::Starting(VisualKind::Screen)
    ));
    assert!(matches!(
        transition.effects.as_slice(),
        [Effect::StartVisual {
            kind: VisualKind::Screen,
            ..
        }]
    ));

    let transition = super::LiveMachine::transition(
        &transition.state,
        &Event::VisualCaptureStarted {
            run_id: "run-1".to_string(),
            kind: VisualKind::Screen,
            result: Ok(super::VisualCaptureHandle {
                kind: VisualKind::Screen,
                stop: Arc::new(|| {}),
            }),
        },
    );
    let active = transition.state;
    let transition = super::LiveMachine::transition(
        &active,
        &Event::VisualFrameCaptured {
            run_id: "run-1".to_string(),
            data: vec![1],
            mime_type: "image/jpeg".to_string(),
        },
    );
    assert!(matches!(
        transition.effects.as_slice(),
        [Effect::SendVideo { .. }]
    ));
}
