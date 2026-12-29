use std::sync::Arc;
use std::sync::mpsc::{Receiver, Sender};
use std::thread;
use std::time::Duration;

use crate::models::{
    PairingCancelledRequest, PairingStartedRequest, PairingStatusRequest,
    PairingStatusRequestPayload, UserTransitionRequest, UserTransitionResponse,
    pairing_cancelled_request, pairing_started_request, pairing_status_request,
    pairing_status_response_payload,
};
use crate::shared::transport::perform_user_transition;

#[derive(Clone, Debug, PartialEq)]
pub struct StartedPairing {
    pub code: String,
    pub pairing_id: String,
    pub expires_at: f64,
    pub link: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum State {
    Idle,
    Starting,
    Showing(StartedPairing),
    Cancelling(StartedPairing),
    Consumed(StartedPairing),
    Cancelled(StartedPairing),
    Expired(StartedPairing),
    Failed { message: String },
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    PairingRequested,
    PairingStarted(Result<StartedPairing, String>),
    StatusReceived(Result<String, String>),
    CancelRequested,
    CancelCompleted(Result<(), String>),
    Dismissed,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Effect {
    StartPairing,
    WaitForStatus { pairing_id: String },
    Cancel { pairing_id: String },
}

#[derive(Clone, Debug, PartialEq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub struct Actors {
    pub start_pairing: Arc<dyn Fn() -> Result<StartedPairing, String> + Send + Sync>,
    pub wait_for_status: Arc<dyn Fn(String) -> Result<String, String> + Send + Sync>,
    pub cancel: Arc<dyn Fn(String) -> Result<(), String> + Send + Sync>,
}

impl Actors {
    pub fn live(api_base_url: String, web_base_url: String) -> Self {
        let start_api = api_base_url.clone();
        let start_web = web_base_url.clone();
        let wait_api = api_base_url.clone();
        let cancel_api = api_base_url;
        Self {
            start_pairing: Arc::new(move || start_pairing(&start_api, &start_web)),
            wait_for_status: Arc::new(move |pairing_id| wait_for_status(&wait_api, &pairing_id)),
            cancel: Arc::new(move |pairing_id| cancel_pairing(&cancel_api, &pairing_id)),
        }
    }
}

fn pairing_started_request() -> UserTransitionRequest {
    UserTransitionRequest::PairingStarted(Box::new(PairingStartedRequest {
        r#type: pairing_started_request::Type::PairingStarted,
        payload: serde_json::json!({}),
    }))
}

fn pairing_status_request(pairing_id: String) -> UserTransitionRequest {
    UserTransitionRequest::PairingStatusRequested(Box::new(PairingStatusRequest {
        r#type: pairing_status_request::Type::PairingStatusRequested,
        payload: Box::new(PairingStatusRequestPayload { pairing_id }),
    }))
}

fn pairing_cancel_request(pairing_id: String) -> UserTransitionRequest {
    UserTransitionRequest::PairingCancelled(Box::new(PairingCancelledRequest {
        r#type: pairing_cancelled_request::Type::PairingCancelled,
        payload: Box::new(PairingStatusRequestPayload { pairing_id }),
    }))
}

fn start_pairing(api_base_url: &str, web_base_url: &str) -> Result<StartedPairing, String> {
    match perform_user_transition(api_base_url, &pairing_started_request())? {
        UserTransitionResponse::PairingStarted(response) => {
            let payload = response.payload;
            let link = format!(
                "{}/link#code={}",
                web_base_url.trim_end_matches('/'),
                url::form_urlencoded::byte_serialize(payload.code.as_bytes()).collect::<String>()
            );
            Ok(StartedPairing {
                code: payload.code,
                pairing_id: payload.pairing_id,
                expires_at: payload.expires_at,
                link,
            })
        }
        UserTransitionResponse::BillingFailed(response) => Err(response.payload.error.message),
        _ => Err("The Agent Please service returned an unexpected pairing response.".to_string()),
    }
}

fn wait_for_status(api_base_url: &str, pairing_id: &str) -> Result<String, String> {
    loop {
        let response = perform_user_transition(
            api_base_url,
            &pairing_status_request(pairing_id.to_string()),
        )?;
        let status = match response {
            UserTransitionResponse::PairingStatus(response) => response.payload.status,
            UserTransitionResponse::BillingFailed(response) => {
                return Err(response.payload.error.message);
            }
            _ => {
                return Err(
                    "The Agent Please service returned an unexpected pairing status.".to_string(),
                );
            }
        };
        let status = match status {
            pairing_status_response_payload::Status::Pending
            | pairing_status_response_payload::Status::Claimed => {
                thread::sleep(Duration::from_secs(2));
                continue;
            }
            pairing_status_response_payload::Status::Consumed => "consumed",
            pairing_status_response_payload::Status::Cancelled => "cancelled",
            pairing_status_response_payload::Status::Expired => "expired",
            pairing_status_response_payload::Status::Failed => "failed",
        };
        return Ok(status.to_string());
    }
}

fn cancel_pairing(api_base_url: &str, pairing_id: &str) -> Result<(), String> {
    match perform_user_transition(
        api_base_url,
        &pairing_cancel_request(pairing_id.to_string()),
    )? {
        UserTransitionResponse::PairingCancelled(_) => Ok(()),
        UserTransitionResponse::BillingFailed(response) => Err(response.payload.error.message),
        _ => Err("The Agent Please service returned an unexpected pairing response.".to_string()),
    }
}

pub struct DeviceEnrollmentMachine {
    pub state: State,
    actors: Actors,
    sender: Sender<Event>,
    receiver: Receiver<Event>,
}

impl DeviceEnrollmentMachine {
    pub fn new(actors: Actors) -> Self {
        let (sender, receiver) = std::sync::mpsc::channel();
        Self {
            state: State::Idle,
            actors,
            sender,
            receiver,
        }
    }

    pub fn transition(state: &State, event: &Event) -> Transition {
        match (state, event) {
            (State::Idle | State::Expired(_) | State::Failed { .. }, Event::PairingRequested) => {
                Transition {
                    state: State::Starting,
                    effects: vec![Effect::StartPairing],
                }
            }
            (State::Starting, Event::PairingStarted(Ok(pairing))) => Transition {
                state: State::Showing(pairing.clone()),
                effects: vec![Effect::WaitForStatus {
                    pairing_id: pairing.pairing_id.clone(),
                }],
            },
            (State::Starting, Event::PairingStarted(Err(message))) => Transition {
                state: State::Failed {
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (State::Showing(_), Event::StatusReceived(Ok(status))) => {
                let state = match status.as_str() {
                    "consumed" => State::Consumed(match state {
                        State::Showing(pairing) => pairing.clone(),
                        _ => {
                            return Transition {
                                state: state.clone(),
                                effects: Vec::new(),
                            };
                        }
                    }),
                    "cancelled" => State::Cancelled(match state {
                        State::Showing(pairing) => pairing.clone(),
                        _ => {
                            return Transition {
                                state: state.clone(),
                                effects: Vec::new(),
                            };
                        }
                    }),
                    _ => State::Expired(match state {
                        State::Showing(pairing) => pairing.clone(),
                        _ => {
                            return Transition {
                                state: state.clone(),
                                effects: Vec::new(),
                            };
                        }
                    }),
                };
                Transition {
                    state,
                    effects: Vec::new(),
                }
            }
            (State::Showing(_), Event::StatusReceived(Err(message))) => Transition {
                state: State::Failed {
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (State::Showing(pairing), Event::CancelRequested) => Transition {
                state: State::Cancelling(pairing.clone()),
                effects: vec![Effect::Cancel {
                    pairing_id: pairing.pairing_id.clone(),
                }],
            },
            (State::Cancelling(_), Event::CancelCompleted(Ok(()))) => {
                let State::Cancelling(pairing) = state else {
                    return Transition {
                        state: state.clone(),
                        effects: Vec::new(),
                    };
                };
                Transition {
                    state: State::Cancelled(pairing.clone()),
                    effects: Vec::new(),
                }
            }
            (State::Cancelling(_), Event::CancelCompleted(Err(message))) => Transition {
                state: State::Failed {
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (
                State::Consumed(_) | State::Cancelled(_) | State::Expired(_) | State::Failed { .. },
                Event::Dismissed,
            ) => Transition {
                state: State::Idle,
                effects: Vec::new(),
            },
            _ => Transition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }

    pub fn apply(&mut self, event: Event) -> Vec<Effect> {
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

    fn run_effect(&self, effect: Effect) {
        let sender = self.sender.clone();
        match effect {
            Effect::StartPairing => {
                let start = Arc::clone(&self.actors.start_pairing);
                thread::spawn(move || {
                    let _ = sender.send(Event::PairingStarted(start()));
                });
            }
            Effect::WaitForStatus { pairing_id } => {
                let wait = Arc::clone(&self.actors.wait_for_status);
                thread::spawn(move || {
                    let _ = sender.send(Event::StatusReceived(wait(pairing_id)));
                });
            }
            Effect::Cancel { pairing_id } => {
                let cancel = Arc::clone(&self.actors.cancel);
                thread::spawn(move || {
                    let _ = sender.send(Event::CancelCompleted(cancel(pairing_id)));
                });
            }
        }
    }
}

#[cfg(test)]
#[path = "device_enrollment_machine.test.rs"]
mod tests;
