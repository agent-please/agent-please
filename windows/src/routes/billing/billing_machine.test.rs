use super::{
    BillingData, BillingMachine, Effect, Event, State, Wallet, history_request,
    wallet_from_response, wallet_request,
};
use crate::models::UserTransitionResponse;

fn billing_data() -> BillingData {
    BillingData {
        wallet: Wallet {
            available_credits: 12,
            starter_credits: 10,
            starter_granted_at: 1_700_000_000_000,
            updated_at: 1_700_000_001_000,
        },
        purchases: Vec::new(),
        sessions: Vec::new(),
    }
}

#[test]
fn start_loads_once_and_refresh_preserves_the_previous_balance() {
    let state = State::Idle;
    let transition = BillingMachine::transition(&state, &Event::Started);
    assert_eq!(transition.state, State::Loading { previous: None });
    assert_eq!(transition.effects, vec![Effect::Load]);

    let state = State::Ready {
        data: billing_data(),
    };
    let transition = BillingMachine::transition(&state, &Event::RefreshRequested);
    assert_eq!(
        transition.state,
        State::Loading {
            previous: Some(billing_data())
        }
    );
}

#[test]
fn loading_success_exposes_the_wallet_and_history() {
    let state = State::Loading { previous: None };
    let transition = BillingMachine::transition(&state, &Event::Loaded(Ok(billing_data())));
    assert_eq!(
        transition.state,
        State::Ready {
            data: billing_data()
        }
    );
}

#[test]
fn billing_requests_match_the_public_transition_contract() {
    assert_eq!(
        serde_json::to_value(wallet_request()).expect("wallet request"),
        serde_json::json!({"type": "billing.wallet.read", "payload": {}})
    );
    assert_eq!(
        serde_json::to_value(history_request()).expect("history request"),
        serde_json::json!({
            "type": "billing.history.read",
            "payload": {"limit": 50}
        })
    );
}

#[test]
fn wallet_response_uses_the_generated_contract_type() {
    let response: UserTransitionResponse = serde_json::from_value(serde_json::json!({
        "type": "billing.wallet",
        "payload": {
            "wallet": {
                "availableCredits": 12,
                "starterCredits": 10,
                "starterGrantedAt": 1_700_000_000_000_i64,
                "updatedAt": 1_700_000_001_000_i64
            }
        }
    }))
    .expect("wallet response");
    assert_eq!(
        wallet_from_response(response).expect("wallet"),
        billing_data().wallet
    );
}
