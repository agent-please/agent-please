use std::sync::Arc;
use std::sync::mpsc::{Receiver, Sender};
use std::thread;

use crate::models::{
    BillingHistoryReadRequest, BillingHistoryReadRequestPayload, BillingWalletReadRequest,
    UserTransitionRequest, UserTransitionResponse, billing_history_read_request,
    billing_wallet_read_request,
};
use crate::shared::transport::perform_user_transition;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Wallet {
    pub available_credits: i32,
    pub starter_credits: i32,
    pub starter_granted_at: i64,
    pub updated_at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Purchase {
    pub id: String,
    pub store: String,
    pub product_id: String,
    pub credits: i32,
    pub amount_cents: i32,
    pub currency: String,
    pub status: String,
    pub purchased_at: i64,
    pub refunded_at: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SessionReceipt {
    pub id: String,
    pub operation: String,
    pub credits: i32,
    pub status: String,
    pub created_at: i64,
    pub refunded_at: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BillingData {
    pub wallet: Wallet,
    pub purchases: Vec<Purchase>,
    pub sessions: Vec<SessionReceipt>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum State {
    Idle,
    Loading {
        previous: Option<BillingData>,
    },
    Ready {
        data: BillingData,
    },
    Failed {
        previous: Option<BillingData>,
        message: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Started,
    RefreshRequested,
    Loaded(Result<BillingData, String>),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    Load,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub struct Actors {
    pub load: Arc<dyn Fn() -> Result<BillingData, String> + Send + Sync>,
}

impl Actors {
    pub fn live(api_base_url: String) -> Self {
        Self {
            load: Arc::new(move || load_billing_data(&api_base_url)),
        }
    }
}

fn wallet_request() -> UserTransitionRequest {
    UserTransitionRequest::BillingWalletRead(Box::new(BillingWalletReadRequest {
        r#type: billing_wallet_read_request::Type::BillingWalletRead,
        payload: serde_json::json!({}),
    }))
}

fn history_request() -> UserTransitionRequest {
    UserTransitionRequest::BillingHistoryRead(Box::new(BillingHistoryReadRequest {
        r#type: billing_history_read_request::Type::BillingHistoryRead,
        payload: Box::new(BillingHistoryReadRequestPayload { limit: Some(50) }),
    }))
}

fn wallet_from_response(response: UserTransitionResponse) -> Result<Wallet, String> {
    match response {
        UserTransitionResponse::BillingWallet(response) => {
            Ok(wallet_from_model(*response.payload.wallet))
        }
        UserTransitionResponse::BillingFailed(response) => Err(response.payload.error.message),
        _ => Err("The Agent Please service returned an unexpected billing response.".to_string()),
    }
}

fn wallet_from_model(wallet: crate::models::BillingWallet) -> Wallet {
    Wallet {
        available_credits: wallet.available_credits,
        starter_credits: wallet.starter_credits,
        starter_granted_at: wallet.starter_granted_at,
        updated_at: wallet.updated_at,
    }
}

fn history_from_response(
    response: UserTransitionResponse,
) -> Result<(Vec<Purchase>, Vec<SessionReceipt>), String> {
    match response {
        UserTransitionResponse::BillingHistory(response) => {
            let payload = response.payload;
            Ok((
                payload
                    .purchases
                    .into_iter()
                    .map(|purchase| Purchase {
                        id: purchase.id,
                        store: format!("{:?}", purchase.store).to_lowercase(),
                        product_id: purchase.product_id,
                        credits: purchase.credits,
                        amount_cents: purchase.amount_cents,
                        currency: purchase.currency,
                        status: format!("{:?}", purchase.status).to_lowercase(),
                        purchased_at: purchase.purchased_at,
                        refunded_at: purchase.refunded_at.flatten(),
                    })
                    .collect(),
                payload
                    .sessions
                    .into_iter()
                    .map(|session| SessionReceipt {
                        id: session.id,
                        operation: format!("{:?}", session.operation).to_lowercase(),
                        credits: session.credits,
                        status: format!("{:?}", session.status).to_lowercase(),
                        created_at: session.created_at,
                        refunded_at: session.refunded_at.flatten(),
                    })
                    .collect(),
            ))
        }
        UserTransitionResponse::BillingFailed(response) => Err(response.payload.error.message),
        _ => Err("The Agent Please service returned an unexpected billing response.".to_string()),
    }
}

fn load_billing_data(api_base_url: &str) -> Result<BillingData, String> {
    let wallet = wallet_from_response(perform_user_transition(api_base_url, &wallet_request())?)?;
    let (purchases, sessions) =
        history_from_response(perform_user_transition(api_base_url, &history_request())?)?;
    Ok(BillingData {
        wallet,
        purchases,
        sessions,
    })
}

pub struct BillingMachine {
    pub state: State,
    actors: Actors,
    sender: Sender<Event>,
    receiver: Receiver<Event>,
}

impl BillingMachine {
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
            (State::Idle | State::Failed { .. }, Event::Started | Event::RefreshRequested) => {
                Transition {
                    state: State::Loading { previous: None },
                    effects: vec![Effect::Load],
                }
            }
            (State::Ready { data }, Event::RefreshRequested) => Transition {
                state: State::Loading {
                    previous: Some(data.clone()),
                },
                effects: vec![Effect::Load],
            },
            (State::Loading { .. }, Event::Loaded(Ok(data))) => Transition {
                state: State::Ready { data: data.clone() },
                effects: Vec::new(),
            },
            (State::Loading { previous }, Event::Loaded(Err(message))) => Transition {
                state: State::Failed {
                    previous: previous.clone(),
                    message: message.clone(),
                },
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
        match effect {
            Effect::Load => {
                let sender = self.sender.clone();
                let load = Arc::clone(&self.actors.load);
                thread::spawn(move || {
                    let _ = sender.send(Event::Loaded(load()));
                });
            }
        }
    }
}

#[cfg(test)]
#[path = "billing_machine.test.rs"]
mod tests;
