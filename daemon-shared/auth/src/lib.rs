use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::time::{Duration, Instant};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use sha2::{Digest, Sha256};

mod auth_machine;

pub use auth_machine::{
    AuthConfiguration, AuthEffect, AuthEvent, AuthMachine, AuthSession, AuthState, AuthTransition,
    AuthorizationRequest,
};
use url::Url;
use uuid::Uuid;

const KEYRING_SERVICE: &str = "dev.agentp.lease.desktop.auth";
fn credential_account_for(debug_argument: bool, configured_channel: Option<String>) -> String {
    let channel = if debug_argument {
        "debug".to_string()
    } else {
        configured_channel.unwrap_or_else(|| "production".to_string())
    };
    if channel == "production" {
        "desktop-session".to_string()
    } else {
        format!("desktop-session-{channel}")
    }
}

fn credential_account() -> String {
    credential_account_for(
        std::env::args().any(|argument| argument == "--debug"),
        std::env::var("AGENT_PLEASE_DAEMON_CHANNEL").ok(),
    )
}
const CALLBACK_TIMEOUT: Duration = Duration::from_secs(300);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthError {
    pub message: String,
}

impl std::fmt::Display for AuthError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for AuthError {}

pub fn load_session() -> Result<Option<AuthSession>, AuthError> {
    let entry =
        keyring::Entry::new(KEYRING_SERVICE, &credential_account()).map_err(|error| AuthError {
            message: format!("Couldn't open the desktop session credential: {error}"),
        })?;
    match entry.get_password() {
        Ok(json) => serde_json::from_str(&json)
            .map(Some)
            .map_err(|error| AuthError {
                message: format!("The desktop session credential was invalid: {error}"),
            }),
        Err(keyring::Error::NoEntry) => Ok(None),
        Err(error) => Err(AuthError {
            message: format!("Couldn't read the desktop session credential: {error}"),
        }),
    }
}

pub fn logout() -> Result<(), AuthError> {
    let entry =
        keyring::Entry::new(KEYRING_SERVICE, &credential_account()).map_err(|error| AuthError {
            message: format!("Couldn't open the desktop session credential: {error}"),
        })?;
    match entry.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(error) => Err(AuthError {
            message: format!("Couldn't clear the desktop session credential: {error}"),
        }),
    }
}

pub fn login(configuration: &AuthConfiguration) -> Result<AuthSession, AuthError> {
    AuthFlowActor {
        listener: None,
        result: None,
    }
    .run(configuration.clone())
}

struct AuthFlowActor {
    listener: Option<TcpListener>,
    result: Option<Result<AuthSession, AuthError>>,
}

impl AuthFlowActor {
    fn run(mut self, configuration: AuthConfiguration) -> Result<AuthSession, AuthError> {
        let mut transition = AuthMachine::start(configuration);
        let mut state = transition.state;
        let mut effects = transition.effects;
        while !effects.is_empty() {
            let event = match effects.remove(0) {
                AuthEffect::PrepareListener { configuration } => {
                    let api_base_url = configuration.api_base_url.clone();
                    match self.prepare_listener(configuration) {
                        Ok((request, listener)) => {
                            self.listener = Some(listener);
                            AuthEvent::ListenerPrepared {
                                request,
                                api_base_url,
                            }
                        }
                        Err(error) => AuthEvent::ListenerFailed {
                            message: error.message,
                        },
                    }
                }
                AuthEffect::OpenBrowser { url } => {
                    println!("Sign in to Agent Please: {url}");
                    if webbrowser::open(&url).is_err() {
                        println!("Open the sign-in URL above in your browser.");
                    }
                    continue;
                }
                AuthEffect::WaitForCallback { .. } => {
                    let listener = match self.listener.take() {
                        Some(listener) => listener,
                        None => {
                            transition = AuthMachine::transition(
                                &state,
                                AuthEvent::CallbackFailed {
                                    message: "The sign-in listener was unavailable.".to_string(),
                                },
                            );
                            state = transition.state;
                            effects = transition.effects;
                            continue;
                        }
                    };
                    match wait_for_callback(listener) {
                        Ok((code, state)) => AuthEvent::CallbackReceived { code, state },
                        Err(error) => AuthEvent::CallbackFailed {
                            message: error.message,
                        },
                    }
                }
                AuthEffect::ExchangeCode {
                    api_base_url,
                    code,
                    verifier,
                    redirect_uri,
                } => match exchange_code(&api_base_url, &code, &verifier, &redirect_uri) {
                    Ok(session) => AuthEvent::ExchangeCompleted { session },
                    Err(error) => AuthEvent::ExchangeFailed {
                        message: error.message,
                    },
                },
                AuthEffect::StoreSession { session } => match save_session(&session) {
                    Ok(()) => AuthEvent::SessionStored,
                    Err(error) => AuthEvent::StoreFailed {
                        message: error.message,
                    },
                },
                AuthEffect::ReturnSession { session } => {
                    self.result = Some(Ok(session));
                    continue;
                }
                AuthEffect::ReturnError { message } => {
                    self.result = Some(Err(AuthError { message }));
                    continue;
                }
            };
            transition = AuthMachine::transition(&state, event);
            state = transition.state;
            effects = transition.effects;
        }
        self.result.unwrap_or_else(|| {
            Err(AuthError {
                message: "The sign-in flow ended without a result.".to_string(),
            })
        })
    }

    fn prepare_listener(
        &self,
        configuration: AuthConfiguration,
    ) -> Result<(AuthorizationRequest, TcpListener), AuthError> {
        let listener = TcpListener::bind("127.0.0.1:0").map_err(|error| AuthError {
            message: format!("Couldn't start the sign-in callback listener: {error}"),
        })?;
        listener.set_nonblocking(true).map_err(|error| AuthError {
            message: format!("Couldn't configure the sign-in callback listener: {error}"),
        })?;
        let port = listener
            .local_addr()
            .map_err(|error| AuthError {
                message: format!("Couldn't read the sign-in callback port: {error}"),
            })?
            .port();
        let redirect_uri = format!("http://127.0.0.1:{port}/callback");
        let verifier = format!("{}{}", Uuid::new_v4().simple(), Uuid::new_v4().simple());
        let state = Uuid::new_v4().to_string();
        let challenge = code_challenge(&verifier);
        let mut authorization_url = Url::parse(&format!(
            "{}/desktop/sign-in",
            configuration.web_base_url.trim_end_matches('/')
        ))
        .map_err(|error| AuthError {
            message: format!("The sign-in URL was invalid: {error}"),
        })?;
        authorization_url
            .query_pairs_mut()
            .append_pair("state", &state)
            .append_pair("code_challenge", &challenge)
            .append_pair("code_challenge_method", "S256")
            .append_pair("redirect_uri", &redirect_uri);
        Ok((
            AuthorizationRequest {
                authorization_url: authorization_url.to_string(),
                redirect_uri,
                verifier,
                state,
                listener_port: port,
            },
            listener,
        ))
    }
}

pub fn code_challenge(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}

pub fn parse_callback_request(request: &str) -> Option<(String, String)> {
    let request_line = request.lines().next()?;
    let mut parts = request_line.split_whitespace();
    if parts.next()? != "GET" {
        return None;
    }
    let target = parts.next()?;
    let url = Url::parse(&format!("http://127.0.0.1{target}")).ok()?;
    if url.path() != "/callback" {
        return None;
    }
    let mut code = None;
    let mut state = None;
    for (name, value) in url.query_pairs() {
        match name.as_ref() {
            "code" => code = Some(value.into_owned()),
            "state" => state = Some(value.into_owned()),
            _ => {}
        }
    }
    Some((code?, state?))
}

fn configure_callback_stream(stream: &TcpStream) -> Result<(), AuthError> {
    stream.set_nonblocking(false).map_err(|error| AuthError {
        message: format!("Couldn't configure the sign-in callback: {error}"),
    })?;
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .map_err(|error| AuthError {
            message: format!("Couldn't configure the sign-in callback: {error}"),
        })
}

fn wait_for_callback(listener: TcpListener) -> Result<(String, String), AuthError> {
    let deadline = Instant::now() + CALLBACK_TIMEOUT;
    loop {
        match listener.accept() {
            Ok((mut stream, _)) => {
                let mut request = Vec::new();
                let mut buffer = [0_u8; 4096];
                configure_callback_stream(&stream)?;
                loop {
                    match stream.read(&mut buffer) {
                        Ok(0) => break,
                        Ok(count) => {
                            request.extend_from_slice(&buffer[..count]);
                            if request.windows(4).any(|window| window == b"\r\n\r\n") {
                                break;
                            }
                        }
                        Err(error) => {
                            return Err(AuthError {
                                message: format!("Couldn't read the sign-in callback: {error}"),
                            });
                        }
                    }
                }
                let request = String::from_utf8_lossy(&request);
                let (code, state) = parse_callback_request(&request).ok_or_else(|| AuthError {
                    message: "The browser returned an invalid sign-in callback.".to_string(),
                })?;
                let body = "<!doctype html><title>Agent Please</title><p>Signed in to Agent Please. You can close this window.</p>";
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes());
                return Ok((code, state));
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                if Instant::now() >= deadline {
                    return Err(AuthError {
                        message: "The sign-in callback timed out.".to_string(),
                    });
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            Err(error) => {
                return Err(AuthError {
                    message: format!("Couldn't accept the sign-in callback: {error}"),
                });
            }
        }
    }
}

fn exchange_code(
    api_base_url: &str,
    code: &str,
    verifier: &str,
    redirect_uri: &str,
) -> Result<AuthSession, AuthError> {
    let body = serde_json::json!({
        "code": code,
        "code_verifier": verifier,
        "redirect_uri": redirect_uri,
    });
    let agent = ureq::Agent::new_with_config(
        ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(30)))
            .build(),
    );
    let mut response = agent
        .post(&format!(
            "{}/desktop/session/exchange",
            api_base_url.trim_end_matches('/')
        ))
        .header("content-type", "application/json")
        .send(serde_json::to_vec(&body).map_err(|error| AuthError {
            message: format!("Couldn't encode the session exchange: {error}"),
        })?)
        .map_err(|error| AuthError {
            message: format!("Couldn't reach Agent Please: {error}"),
        })?;
    let status = response.status().as_u16();
    let response_body = response
        .body_mut()
        .read_to_string()
        .map_err(|error| AuthError {
            message: format!("Couldn't read the session exchange response: {error}"),
        })?;
    if !(200..300).contains(&status) {
        return Err(AuthError {
            message: format!("Agent Please HTTP {status}: {response_body}"),
        });
    }
    let envelope: serde_json::Value =
        serde_json::from_str(&response_body).map_err(|error| AuthError {
            message: format!("The session exchange response was invalid: {error}"),
        })?;
    let payload = envelope.get("payload").ok_or_else(|| AuthError {
        message: "The session exchange response was missing its payload.".to_string(),
    })?;
    let token = payload
        .get("token")
        .and_then(serde_json::Value::as_str)
        .ok_or_else(|| AuthError {
            message: "The session exchange response was missing its token.".to_string(),
        })?;
    let user_id = payload
        .get("user")
        .and_then(|user| user.get("id"))
        .and_then(serde_json::Value::as_str)
        .ok_or_else(|| AuthError {
            message: "The session exchange response was missing its user.".to_string(),
        })?;
    let expires_at = payload
        .get("expiresAt")
        .and_then(serde_json::Value::as_i64)
        .ok_or_else(|| AuthError {
            message: "The session exchange response was missing its expiry.".to_string(),
        })?;
    Ok(AuthSession {
        token: token.to_string(),
        user_id: user_id.to_string(),
        expires_at,
    })
}

fn save_session(session: &AuthSession) -> Result<(), AuthError> {
    let json = serde_json::to_string(session).map_err(|error| AuthError {
        message: format!("Couldn't encode the desktop session: {error}"),
    })?;
    let entry =
        keyring::Entry::new(KEYRING_SERVICE, &credential_account()).map_err(|error| AuthError {
            message: format!("Couldn't open the desktop session credential: {error}"),
        })?;
    entry.set_password(&json).map_err(|error| AuthError {
        message: format!("Couldn't store the desktop session credential: {error}"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pkce_challenge_matches_rfc7636_vector() {
        assert_eq!(
            code_challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        );
    }

    #[test]
    fn callback_request_extracts_code_and_state() {
        let request = "GET /callback?code=abc123&state=state-1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n";
        assert_eq!(
            parse_callback_request(request),
            Some(("abc123".to_string(), "state-1".to_string()))
        );
        assert_eq!(parse_callback_request("POST /callback HTTP/1.1"), None);
        assert_eq!(
            parse_callback_request("GET /other?code=a&state=b HTTP/1.1"),
            None
        );
    }

    #[test]
    fn debug_argument_uses_the_debug_credential_account() {
        assert_eq!(credential_account_for(true, None), "desktop-session-debug");
        assert_eq!(
            credential_account_for(false, Some("debug".to_string())),
            "desktop-session-debug"
        );
        assert_eq!(credential_account_for(false, None), "desktop-session");
    }

    #[test]
    fn callback_stream_waits_for_request_bytes() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let writer = std::thread::spawn(move || {
            let mut stream = TcpStream::connect(address).unwrap();
            std::thread::sleep(Duration::from_millis(100));
            stream.write_all(b"hello").unwrap();
        });
        let (mut reader, _) = listener.accept().unwrap();
        reader.set_nonblocking(true).unwrap();
        configure_callback_stream(&reader).unwrap();
        let mut request = [0_u8; 5];
        reader.read_exact(&mut request).unwrap();
        writer.join().unwrap();
        assert_eq!(&request, b"hello");
    }
}
