use std::time::Duration;

use crate::models::{ErrorResponse, UserTransitionRequest, UserTransitionResponse};
use crate::routes::auth::auth_machine::read_api_session;

const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

pub fn perform_user_transition(
    api_base_url: &str,
    request: &UserTransitionRequest,
) -> Result<UserTransitionResponse, String> {
    let session = read_api_session()?.ok_or_else(|| "Sign in again to continue.".to_string())?;
    let url = format!(
        "{}/user/{}/transition",
        api_base_url.trim_end_matches('/'),
        session.user_id
    );
    let body = serde_json::to_vec(request)
        .map_err(|error| format!("Couldn't encode the Agent Please request: {error}"))?;
    let agent = ureq::Agent::new_with_config(
        ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(REQUEST_TIMEOUT))
            .build(),
    );
    let mut response = agent
        .post(&url)
        .header("Accept", "application/json")
        .header("Content-Type", "application/json")
        .header("Authorization", format!("Bearer {}", session.token))
        .send(body)
        .map_err(|error| format!("Couldn't reach the Agent Please service: {error}"))?;
    let status = response.status().as_u16();
    let response_body = response
        .body_mut()
        .read_to_string()
        .map_err(|error| format!("Couldn't read the Agent Please response: {error}"))?;
    if !(200..300).contains(&status) {
        if let Ok(envelope) = serde_json::from_str::<ErrorResponse>(&response_body) {
            return Err(envelope.payload.error.message);
        }
        if response_body.trim().is_empty() {
            return Err(format!("The Agent Please service returned HTTP {status}."));
        }
        return Err(response_body);
    }
    serde_json::from_str(&response_body)
        .map_err(|error| format!("The Agent Please response was invalid: {error}"))
}
