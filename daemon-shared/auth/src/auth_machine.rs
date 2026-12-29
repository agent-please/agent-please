use jiff::Timestamp;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthConfiguration {
    pub web_base_url: String,
    pub api_base_url: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AuthSession {
    pub token: String,
    pub user_id: String,
    pub expires_at: i64,
}

impl AuthSession {
    pub fn is_expired(&self, now: Timestamp) -> bool {
        self.expires_at <= now.as_millisecond() + 60_000
    }

    pub fn is_expired_now(&self) -> bool {
        self.is_expired(Timestamp::now())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthorizationRequest {
    pub authorization_url: String,
    pub redirect_uri: String,
    pub verifier: String,
    pub state: String,
    pub listener_port: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AuthState {
    Preparing {
        configuration: AuthConfiguration,
    },
    WaitingForCallback {
        request: AuthorizationRequest,
        api_base_url: String,
    },
    Exchanging {
        api_base_url: String,
        code: String,
        verifier: String,
        redirect_uri: String,
    },
    Authenticated {
        session: AuthSession,
    },
    Failed {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AuthEvent {
    ListenerPrepared {
        request: AuthorizationRequest,
        api_base_url: String,
    },
    ListenerFailed {
        message: String,
    },
    CallbackReceived {
        code: String,
        state: String,
    },
    CallbackFailed {
        message: String,
    },
    ExchangeCompleted {
        session: AuthSession,
    },
    ExchangeFailed {
        message: String,
    },
    SessionStored,
    StoreFailed {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AuthEffect {
    PrepareListener {
        configuration: AuthConfiguration,
    },
    OpenBrowser {
        url: String,
    },
    WaitForCallback {
        listener_port: u16,
    },
    ExchangeCode {
        api_base_url: String,
        code: String,
        verifier: String,
        redirect_uri: String,
    },
    StoreSession {
        session: AuthSession,
    },
    ReturnSession {
        session: AuthSession,
    },
    ReturnError {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthTransition {
    pub state: AuthState,
    pub effects: Vec<AuthEffect>,
}

pub struct AuthMachine;

impl AuthMachine {
    pub fn start(configuration: AuthConfiguration) -> AuthTransition {
        AuthTransition {
            state: AuthState::Preparing {
                configuration: configuration.clone(),
            },
            effects: vec![AuthEffect::PrepareListener { configuration }],
        }
    }

    pub fn transition(state: &AuthState, event: AuthEvent) -> AuthTransition {
        match (state, event) {
            (
                AuthState::Preparing { .. },
                AuthEvent::ListenerPrepared {
                    request,
                    api_base_url,
                },
            ) => AuthTransition {
                state: AuthState::WaitingForCallback {
                    request: request.clone(),
                    api_base_url,
                },
                effects: vec![
                    AuthEffect::OpenBrowser {
                        url: request.authorization_url,
                    },
                    AuthEffect::WaitForCallback {
                        listener_port: request.listener_port,
                    },
                ],
            },
            (AuthState::Preparing { .. }, AuthEvent::ListenerFailed { message }) => failed(message),
            (
                AuthState::WaitingForCallback {
                    request,
                    api_base_url,
                },
                AuthEvent::CallbackReceived { code, state },
            ) => {
                if state != request.state {
                    return failed("The sign-in callback state did not match.".to_string());
                }
                AuthTransition {
                    state: AuthState::Exchanging {
                        api_base_url: api_base_url.clone(),
                        code: code.clone(),
                        verifier: request.verifier.clone(),
                        redirect_uri: request.redirect_uri.clone(),
                    },
                    effects: vec![AuthEffect::ExchangeCode {
                        api_base_url: api_base_url.clone(),
                        code,
                        verifier: request.verifier.clone(),
                        redirect_uri: request.redirect_uri.clone(),
                    }],
                }
            }
            (AuthState::WaitingForCallback { .. }, AuthEvent::CallbackFailed { message }) => {
                failed(message)
            }
            (AuthState::Exchanging { .. }, AuthEvent::ExchangeCompleted { session }) => {
                AuthTransition {
                    state: AuthState::Authenticated {
                        session: session.clone(),
                    },
                    effects: vec![AuthEffect::StoreSession { session }],
                }
            }
            (AuthState::Exchanging { .. }, AuthEvent::ExchangeFailed { message }) => {
                failed(message)
            }
            (AuthState::Authenticated { session }, AuthEvent::SessionStored) => AuthTransition {
                state: AuthState::Authenticated {
                    session: session.clone(),
                },
                effects: vec![AuthEffect::ReturnSession {
                    session: session.clone(),
                }],
            },
            (AuthState::Authenticated { .. }, AuthEvent::StoreFailed { message }) => {
                failed(message)
            }
            (state, _) => AuthTransition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }
}

fn failed(message: String) -> AuthTransition {
    AuthTransition {
        state: AuthState::Failed {
            message: message.clone(),
        },
        effects: vec![AuthEffect::ReturnError { message }],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn configuration() -> AuthConfiguration {
        AuthConfiguration {
            web_base_url: "https://agentp.lease".to_string(),
            api_base_url: "https://api.agentp.lease".to_string(),
        }
    }

    fn request() -> AuthorizationRequest {
        AuthorizationRequest {
            authorization_url: "https://agentp.lease/desktop/sign-in".to_string(),
            redirect_uri: "http://127.0.0.1:1234/callback".to_string(),
            verifier: "verifier".to_string(),
            state: "state".to_string(),
            listener_port: 1234,
        }
    }

    #[test]
    fn listener_preparation_opens_browser_and_waits_for_callback() {
        let start = AuthMachine::start(configuration());
        assert!(matches!(
            start.effects.as_slice(),
            [AuthEffect::PrepareListener { .. }]
        ));
        let transition = AuthMachine::transition(
            &start.state,
            AuthEvent::ListenerPrepared {
                request: request(),
                api_base_url: "https://api.agentp.lease".to_string(),
            },
        );
        assert!(matches!(
            transition.effects.as_slice(),
            [
                AuthEffect::OpenBrowser { .. },
                AuthEffect::WaitForCallback { .. }
            ]
        ));
    }

    #[test]
    fn callback_state_mismatch_fails_without_exchange() {
        let transition = AuthMachine::transition(
            &AuthState::WaitingForCallback {
                request: request(),
                api_base_url: "https://api.agentp.lease".to_string(),
            },
            AuthEvent::CallbackReceived {
                code: "code".to_string(),
                state: "wrong".to_string(),
            },
        );
        assert!(matches!(transition.state, AuthState::Failed { .. }));
        assert!(matches!(
            transition.effects.as_slice(),
            [AuthEffect::ReturnError { .. }]
        ));
    }

    #[test]
    fn exchange_stores_then_returns_the_session() {
        let session = AuthSession {
            token: "token".to_string(),
            user_id: "user".to_string(),
            expires_at: 123,
        };
        let exchanging = AuthMachine::transition(
            &AuthState::WaitingForCallback {
                request: request(),
                api_base_url: "https://api.agentp.lease".to_string(),
            },
            AuthEvent::CallbackReceived {
                code: "code".to_string(),
                state: "state".to_string(),
            },
        )
        .state;
        let authenticated = AuthMachine::transition(
            &exchanging,
            AuthEvent::ExchangeCompleted {
                session: session.clone(),
            },
        );
        assert!(matches!(
            authenticated.effects.as_slice(),
            [AuthEffect::StoreSession { .. }]
        ));
        let returned = AuthMachine::transition(&authenticated.state, AuthEvent::SessionStored);
        assert_eq!(
            returned.effects,
            vec![AuthEffect::ReturnSession { session }]
        );
    }
}
