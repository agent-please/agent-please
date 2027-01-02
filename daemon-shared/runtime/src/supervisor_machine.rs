use std::collections::VecDeque;
use std::time::Duration;

use agent_please_daemon_transport::{RelayConfiguration, RelayConnection, RelayEvent, connect};
use tokio::sync::mpsc;
use tokio::time::Instant;

use crate::daemon_machine::{DaemonCore, DaemonError};
use crate::status::DaemonStatusTracker;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DaemonSupervisorControl {
    Reconnect,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DaemonSupervisorState {
    Idle,
    Connecting { attempt: u32 },
    Connected { reconnect_attempt: u32 },
    WaitingToReconnect { attempt: u32, delay: Duration },
    Stopped,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DaemonSupervisorEvent {
    Start,
    ConnectionEstablished,
    ConnectionAttemptFailed,
    ConnectionLost { reason: Option<String> },
    ReconnectTimerElapsed,
    ReconnectRequested,
    StopRequested,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DaemonSupervisorEffect {
    OpenConnection,
    ScheduleReconnect { delay: Duration },
    CloseConnection,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DaemonSupervisorTransition {
    pub state: DaemonSupervisorState,
    pub effects: Vec<DaemonSupervisorEffect>,
}

pub struct DaemonSupervisorMachine;

impl DaemonSupervisorMachine {
    pub fn start() -> DaemonSupervisorTransition {
        Self::transition(&DaemonSupervisorState::Idle, DaemonSupervisorEvent::Start)
    }

    pub fn transition(
        state: &DaemonSupervisorState,
        event: DaemonSupervisorEvent,
    ) -> DaemonSupervisorTransition {
        if matches!(state, DaemonSupervisorState::Stopped) {
            return DaemonSupervisorTransition {
                state: state.clone(),
                effects: Vec::new(),
            };
        }
        match (state, event) {
            (DaemonSupervisorState::Idle, DaemonSupervisorEvent::Start) => connecting(1),
            (
                DaemonSupervisorState::Connecting { attempt },
                DaemonSupervisorEvent::ConnectionEstablished,
            ) => DaemonSupervisorTransition {
                state: DaemonSupervisorState::Connected {
                    reconnect_attempt: *attempt,
                },
                effects: Vec::new(),
            },
            (
                DaemonSupervisorState::Connecting { attempt },
                DaemonSupervisorEvent::ConnectionAttemptFailed,
            ) => waiting_to_reconnect(*attempt),
            (
                DaemonSupervisorState::Connected { reconnect_attempt },
                DaemonSupervisorEvent::ConnectionLost { .. },
            ) => waiting_to_reconnect(*reconnect_attempt),
            (
                DaemonSupervisorState::WaitingToReconnect { attempt, .. },
                DaemonSupervisorEvent::ReconnectTimerElapsed,
            ) => connecting(*attempt),
            (_, DaemonSupervisorEvent::ReconnectRequested) => DaemonSupervisorTransition {
                state: DaemonSupervisorState::Connecting { attempt: 1 },
                effects: vec![
                    DaemonSupervisorEffect::CloseConnection,
                    DaemonSupervisorEffect::OpenConnection,
                ],
            },
            (_, DaemonSupervisorEvent::StopRequested) => DaemonSupervisorTransition {
                state: DaemonSupervisorState::Stopped,
                effects: vec![DaemonSupervisorEffect::CloseConnection],
            },
            (state, _) => DaemonSupervisorTransition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }
}

fn connecting(attempt: u32) -> DaemonSupervisorTransition {
    DaemonSupervisorTransition {
        state: DaemonSupervisorState::Connecting { attempt },
        effects: vec![DaemonSupervisorEffect::OpenConnection],
    }
}

fn waiting_to_reconnect(previous_attempt: u32) -> DaemonSupervisorTransition {
    let attempt = previous_attempt.saturating_add(1);
    let delay = reconnect_delay(previous_attempt);
    DaemonSupervisorTransition {
        state: DaemonSupervisorState::WaitingToReconnect { attempt, delay },
        effects: vec![DaemonSupervisorEffect::ScheduleReconnect { delay }],
    }
}

fn reconnect_delay(attempt: u32) -> Duration {
    let shift = attempt.saturating_sub(1);
    let seconds = 1_u64.checked_shl(shift).unwrap_or(u64::MAX).min(60);
    Duration::from_secs(seconds)
}

pub async fn run_supervisor(
    configuration: RelayConfiguration,
    core: DaemonCore,
    mut control: mpsc::UnboundedReceiver<DaemonSupervisorControl>,
    status: DaemonStatusTracker,
) -> Result<(), DaemonError> {
    let (relay_event_sender, mut relay_event_receiver) = mpsc::channel(256);
    let mut task_events = core.subscribe();
    let mut transition = DaemonSupervisorMachine::start();
    let mut state = transition.state;
    let mut pending_effects = VecDeque::from(transition.effects);
    let mut connection: Option<RelayConnection> = None;
    let mut reconnect_deadline: Option<Instant> = None;
    let mut control_open = true;
    status.set_relay_state("connecting", None);

    loop {
        while let Some(effect) = pending_effects.pop_front() {
            match effect {
                DaemonSupervisorEffect::OpenConnection => {
                    match connect(configuration.clone(), relay_event_sender.clone()).await {
                        Ok(established) => {
                            connection = Some(established);
                            status.set_relay_state("connected", None);
                            transition = DaemonSupervisorMachine::transition(
                                &state,
                                DaemonSupervisorEvent::ConnectionEstablished,
                            );
                        }
                        Err(error) => {
                            eprintln!("relay connection failed: {}", error.message);
                            status.set_relay_state("reconnecting", Some(error.message.clone()));
                            transition = DaemonSupervisorMachine::transition(
                                &state,
                                DaemonSupervisorEvent::ConnectionAttemptFailed,
                            );
                        }
                    }
                    state = transition.state;
                    pending_effects.extend(transition.effects.drain(..));
                }
                DaemonSupervisorEffect::ScheduleReconnect { delay } => {
                    reconnect_deadline = Some(Instant::now() + delay);
                }
                DaemonSupervisorEffect::CloseConnection => {
                    if let Some(connection) = connection.take() {
                        connection.close().await;
                    }
                }
            }
        }

        if matches!(state, DaemonSupervisorState::Stopped) {
            break;
        }

        tokio::select! {
            relay_event = relay_event_receiver.recv() => {
                match relay_event {
                    Some(RelayEvent::Disconnected { reason }) => {
                        if let Some(connection) = connection.take() {
                            connection.close().await;
                        }
                        status.set_relay_state("reconnecting", reason.clone());
                        transition = DaemonSupervisorMachine::transition(
                            &state,
                            DaemonSupervisorEvent::ConnectionLost { reason },
                        );
                    }
                    Some(RelayEvent::Command { from, envelope }) => {
                        match core.handle_command(envelope).await {
                            Ok(events) => {
                                for event in events {
                                    if let Some(connection) = &connection {
                                        let _ = connection.send_event(Some(&from.id), event);
                                    }
                                }
                            }
                            Err(error) => {
                                eprintln!("command failed: {}", error.message);
                            }
                        }
                        continue;
                    }
                    Some(RelayEvent::Error { code, message }) => {
                        eprintln!("relay error {code}: {message}");
                        continue;
                    }
                    Some(_) => continue,
                    None => {
                        if let Some(connection) = connection.take() {
                            connection.close().await;
                        }
                        status.set_relay_state("reconnecting", None);
                        transition = DaemonSupervisorMachine::transition(
                            &state,
                            DaemonSupervisorEvent::ConnectionLost { reason: None },
                        );
                    }
                }
                state = transition.state;
                pending_effects.extend(transition.effects.drain(..));
            }
            task_event = task_events.recv() => {
                match task_event {
                    Ok(event) => {
                        if let Some(connection) = &connection {
                            let _ = connection.send_event(None, event);
                        }
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                        transition = DaemonSupervisorMachine::transition(
                            &state,
                            DaemonSupervisorEvent::StopRequested,
                        );
                        state = transition.state;
                        pending_effects.extend(transition.effects.drain(..));
                    }
                }
            }
            command = control.recv(), if control_open => {
                match command {
                    Some(DaemonSupervisorControl::Reconnect) => {
                        reconnect_deadline = None;
                        status.set_relay_state("reconnecting", None);
                        transition = DaemonSupervisorMachine::transition(
                            &state,
                            DaemonSupervisorEvent::ReconnectRequested,
                        );
                        state = transition.state;
                        pending_effects.extend(transition.effects.drain(..));
                    }
                    None => control_open = false,
                }
            }
            _ = async {
                match reconnect_deadline {
                    Some(deadline) => tokio::time::sleep_until(deadline).await,
                    None => std::future::pending::<()>().await,
                }
            }, if reconnect_deadline.is_some() => {
                reconnect_deadline = None;
                status.set_relay_state("reconnecting", None);
                transition = DaemonSupervisorMachine::transition(
                    &state,
                    DaemonSupervisorEvent::ReconnectTimerElapsed,
                );
                state = transition.state;
                pending_effects.extend(transition.effects.drain(..));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reconnect_request_closes_then_reopens_the_connection() {
        let connected = DaemonSupervisorState::Connected {
            reconnect_attempt: 1,
        };
        let transition = DaemonSupervisorMachine::transition(
            &connected,
            DaemonSupervisorEvent::ReconnectRequested,
        );
        assert_eq!(
            transition.state,
            DaemonSupervisorState::Connecting { attempt: 1 }
        );
        assert_eq!(
            transition.effects,
            vec![
                DaemonSupervisorEffect::CloseConnection,
                DaemonSupervisorEffect::OpenConnection,
            ]
        );
    }

    #[test]
    fn start_opens_the_first_connection() {
        let transition = DaemonSupervisorMachine::start();

        assert_eq!(
            transition.state,
            DaemonSupervisorState::Connecting { attempt: 1 }
        );
        assert_eq!(
            transition.effects,
            vec![DaemonSupervisorEffect::OpenConnection]
        );
    }

    #[test]
    fn failed_attempts_back_off_and_open_the_next_attempt() {
        let connecting = DaemonSupervisorMachine::start();
        let first = DaemonSupervisorMachine::transition(
            &connecting.state,
            DaemonSupervisorEvent::ConnectionAttemptFailed,
        );
        assert_eq!(
            first.state,
            DaemonSupervisorState::WaitingToReconnect {
                attempt: 2,
                delay: Duration::from_secs(1),
            }
        );
        assert_eq!(
            first.effects,
            vec![DaemonSupervisorEffect::ScheduleReconnect {
                delay: Duration::from_secs(1),
            }]
        );

        let retrying = DaemonSupervisorMachine::transition(
            &first.state,
            DaemonSupervisorEvent::ReconnectTimerElapsed,
        );
        assert_eq!(
            retrying.state,
            DaemonSupervisorState::Connecting { attempt: 2 }
        );
        assert_eq!(
            retrying.effects,
            vec![DaemonSupervisorEffect::OpenConnection]
        );

        let second = DaemonSupervisorMachine::transition(
            &retrying.state,
            DaemonSupervisorEvent::ConnectionAttemptFailed,
        );
        assert_eq!(
            second.state,
            DaemonSupervisorState::WaitingToReconnect {
                attempt: 3,
                delay: Duration::from_secs(2),
            }
        );
    }

    #[test]
    fn reconnect_delay_is_capped_at_one_minute() {
        for (attempt, expected_seconds) in [(1, 1), (2, 2), (6, 32), (7, 60), (20, 60)] {
            assert_eq!(
                reconnect_delay(attempt),
                Duration::from_secs(expected_seconds)
            );
        }
    }

    #[test]
    fn an_established_connection_reconnects_from_its_current_attempt() {
        let connecting = DaemonSupervisorMachine::start();
        let connected = DaemonSupervisorMachine::transition(
            &connecting.state,
            DaemonSupervisorEvent::ConnectionEstablished,
        );
        assert_eq!(
            connected.state,
            DaemonSupervisorState::Connected {
                reconnect_attempt: 1
            }
        );

        let lost = DaemonSupervisorMachine::transition(
            &connected.state,
            DaemonSupervisorEvent::ConnectionLost {
                reason: Some("network changed".to_string()),
            },
        );
        assert_eq!(
            lost.state,
            DaemonSupervisorState::WaitingToReconnect {
                attempt: 2,
                delay: Duration::from_secs(1),
            }
        );
    }

    #[test]
    fn stop_is_terminal_and_closes_the_connection() {
        let connected = DaemonSupervisorMachine::transition(
            &DaemonSupervisorMachine::start().state,
            DaemonSupervisorEvent::ConnectionEstablished,
        );
        let stopped = DaemonSupervisorMachine::transition(
            &connected.state,
            DaemonSupervisorEvent::StopRequested,
        );
        assert_eq!(stopped.state, DaemonSupervisorState::Stopped);
        assert_eq!(
            stopped.effects,
            vec![DaemonSupervisorEffect::CloseConnection]
        );

        let late = DaemonSupervisorMachine::transition(
            &stopped.state,
            DaemonSupervisorEvent::ReconnectTimerElapsed,
        );
        assert_eq!(late.state, DaemonSupervisorState::Stopped);
        assert!(late.effects.is_empty());
    }

    #[test]
    fn out_of_order_timer_events_are_ignored() {
        let connecting = DaemonSupervisorMachine::start();
        let transition = DaemonSupervisorMachine::transition(
            &connecting.state,
            DaemonSupervisorEvent::ReconnectTimerElapsed,
        );
        assert_eq!(transition.state, connecting.state);
        assert!(transition.effects.is_empty());
    }
}
