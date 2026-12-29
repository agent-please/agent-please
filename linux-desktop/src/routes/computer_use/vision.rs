use std::sync::Mutex;
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use chrono::{DateTime, Utc};
use hmac::{Hmac, KeyInit, Mac};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::models::{
    ThinkingTransport, UserTransitionRequest, UserTransitionResponse, VisionSessionRequestPayload,
    VisionSessionRequestedRequest, VisionSessionResponse, vision_session_requested_request,
};
use crate::shared::transport::perform_user_transition;

use super::computer_use_machine::{
    Action, Decision, Observation, Request, decision_criteria, decision_for_choice,
};

const SYSTEM_PROMPT: &str = r#"
You are a precise desktop computer-use controller. Choose exactly one next
action for the user's goal using the screenshot and accessibility data.
Return only the action identifier. Prefer an accessibility action when one
matches the visible control. Use click:x,y with coordinates from 0 to 1000
relative to the screenshot only when no accessibility action fits. Return
done only when the goal is visibly complete.
"#;

#[derive(Clone)]
struct VisionSession {
    transport: ThinkingTransport,
    expires_at: DateTime<Utc>,
}

impl VisionSession {
    fn from_response(response: VisionSessionResponse) -> Self {
        let transport = *response.transport;
        let expires_at = match &transport {
            ThinkingTransport::AwsBedrock(transport) => transport.credentials.expires_at,
            ThinkingTransport::GoogleVertex(transport) => transport.expires_at,
            ThinkingTransport::AzureResponses(transport) => transport.expires_at,
        }
        .with_timezone(&Utc);
        Self {
            transport,
            expires_at,
        }
    }
}

pub struct VisionClient {
    api_base_url: String,
    session: Mutex<Option<VisionSession>>,
}

impl VisionClient {
    pub fn new(api_base_url: String) -> Self {
        Self {
            api_base_url,
            session: Mutex::new(None),
        }
    }

    pub fn decide(
        &self,
        request: &Request,
        observation: &Observation,
        step: usize,
        last_action: Option<Action>,
    ) -> Result<Decision, String> {
        let screenshot = observation
            .screenshot_jpeg
            .as_ref()
            .ok_or_else(|| "A screenshot is required for visual computer use.".to_string())?;
        let session = self.session()?;
        let criteria = decision_criteria(
            observation,
            &request.inputs.keys().cloned().collect::<Vec<_>>(),
        );
        let prompt = format!(
            "Goal: {}\nStep: {}\nLast action: {}\nApp: {}\nWindow: {}\nAvailable actions:\n{}\nclick:x,y: click normalized screenshot coordinates from 0 to 1000\nscroll:down: scroll down\nscroll:up: scroll up\ndone: the goal is complete\nescalate: the screen is ambiguous",
            request.goal,
            step,
            last_action
                .map(|action| format!("{action:?}"))
                .unwrap_or_else(|| "none".to_string()),
            observation.app.name,
            observation.window_title.as_deref().unwrap_or(""),
            criteria
                .iter()
                .map(|(choice, description)| format!("{choice}: {description}"))
                .collect::<Vec<_>>()
                .join("\n"),
        );
        let text = match &session.transport {
            ThinkingTransport::AwsBedrock(transport) => {
                aws_decision(transport, &prompt, screenshot)
            }
            ThinkingTransport::GoogleVertex(transport) => {
                google_decision(transport, &prompt, screenshot)
            }
            ThinkingTransport::AzureResponses(transport) => {
                azure_decision(transport, &prompt, screenshot)
            }
        }?;
        let choice = text
            .trim()
            .lines()
            .next()
            .unwrap_or_default()
            .trim()
            .trim_matches('`')
            .to_string();
        if choice.is_empty() {
            return Ok(Decision::Escalate(
                "The vision model returned no action.".to_string(),
            ));
        }
        Ok(decision_for_choice(&choice, request, observation))
    }

    fn session(&self) -> Result<VisionSession, String> {
        let mut cached = self
            .session
            .lock()
            .map_err(|_| "The vision session is unavailable.".to_string())?;
        if let Some(session) = cached.as_ref()
            && session.expires_at > Utc::now() + chrono::Duration::seconds(60)
        {
            return Ok(session.clone());
        }
        let request = UserTransitionRequest::VisionSessionRequested(Box::new(
            VisionSessionRequestedRequest {
                r#type: vision_session_requested_request::Type::VisionSessionRequested,
                payload: Box::new(VisionSessionRequestPayload::new()),
            },
        ));
        let session = match perform_user_transition(&self.api_base_url, &request)? {
            UserTransitionResponse::VisionSessionCreated(response) => {
                VisionSession::from_response(*response.payload)
            }
            UserTransitionResponse::VisionSessionFailed(response) => {
                return Err(response.payload.error.message);
            }
            _ => {
                return Err(
                    "The Agent Please service returned an unexpected vision response.".to_string(),
                );
            }
        };
        *cached = Some(session.clone());
        Ok(session)
    }
}

fn google_decision(
    transport: &crate::models::ThinkingGoogleTransport,
    prompt: &str,
    screenshot: &[u8],
) -> Result<String, String> {
    let endpoint = if transport.location == "us" || transport.location == "eu" {
        format!(
            "https://aiplatform.{}.rep.googleapis.com",
            transport.location
        )
    } else {
        format!("https://{}-aiplatform.googleapis.com", transport.location)
    };
    let url = format!(
        "{endpoint}/v1beta1/projects/{}/locations/{}/publishers/google/models/{}:generateContent",
        transport.project_id, transport.location, transport.model_id
    );
    let body = json!({
        "systemInstruction": {
            "parts": [{ "text": SYSTEM_PROMPT }]
        },
        "contents": [{
            "role": "user",
            "parts": [
                { "text": prompt },
                {
                    "inlineData": {
                        "mimeType": "image/jpeg",
                        "data": BASE64.encode(screenshot),
                    }
                }
            ]
        }]
    });
    let payload = serde_json::to_vec(&body)
        .map_err(|error| format!("Couldn't encode the vision request: {error}"))?;
    let agent = http_agent()?;
    let mut response = agent
        .post(&url)
        .header("content-type", "application/json")
        .header(
            "authorization",
            format!("Bearer {}", transport.access_token),
        )
        .send(payload)
        .map_err(|error| format!("Couldn't reach Vertex: {error}"))?;
    let status = response.status().as_u16();
    let body = response
        .body_mut()
        .read_to_string()
        .map_err(|error| format!("Couldn't read the Vertex response: {error}"))?;
    let root = parse_http_response(status, body, "Vertex")?;
    let text = root
        .get("candidates")
        .and_then(Value::as_array)
        .and_then(|candidates| candidates.first())
        .and_then(|candidate| candidate.get("content"))
        .and_then(|content| content.get("parts"))
        .and_then(Value::as_array)
        .map(|parts| {
            parts
                .iter()
                .filter_map(|part| part.get("text").and_then(Value::as_str))
                .collect::<Vec<_>>()
                .join("\n")
        })
        .unwrap_or_default();
    if text.is_empty() {
        return Err("Vertex returned no vision action.".to_string());
    }
    Ok(text)
}

fn azure_decision(
    transport: &crate::models::ThinkingAzureTransport,
    prompt: &str,
    screenshot: &[u8],
) -> Result<String, String> {
    let url = format!("{}/responses", transport.endpoint.trim_end_matches('/'));
    let body = json!({
        "model": transport.deployment,
        "instructions": SYSTEM_PROMPT,
        "input": [{
            "role": "user",
            "content": [
                { "type": "input_text", "text": prompt },
                {
                    "type": "input_image",
                    "image_url": format!(
                        "data:image/jpeg;base64,{}",
                        BASE64.encode(screenshot)
                    ),
                }
            ]
        }]
    });
    let payload = serde_json::to_vec(&body)
        .map_err(|error| format!("Couldn't encode the vision request: {error}"))?;
    let agent = http_agent()?;
    let mut response = agent
        .post(&url)
        .header("content-type", "application/json")
        .header(
            "authorization",
            format!("Bearer {}", transport.access_token),
        )
        .send(payload)
        .map_err(|error| format!("Couldn't reach Azure: {error}"))?;
    let status = response.status().as_u16();
    let body = response
        .body_mut()
        .read_to_string()
        .map_err(|error| format!("Couldn't read the Azure response: {error}"))?;
    let root = parse_http_response(status, body, "Azure")?;
    if let Some(text) = root.get("output_text").and_then(Value::as_str) {
        return Ok(text.to_string());
    }
    let text = root
        .get("output")
        .and_then(Value::as_array)
        .map(|output| {
            output
                .iter()
                .filter(|item| item.get("type").and_then(Value::as_str) == Some("message"))
                .filter_map(|item| item.get("content").and_then(Value::as_array))
                .flatten()
                .filter(|block| block.get("type").and_then(Value::as_str) == Some("output_text"))
                .filter_map(|block| block.get("text").and_then(Value::as_str))
                .collect::<Vec<_>>()
                .join("\n")
        })
        .unwrap_or_default();
    if text.is_empty() {
        return Err("Azure returned no vision action.".to_string());
    }
    Ok(text)
}

fn aws_decision(
    transport: &crate::models::ThinkingAwsTransport,
    prompt: &str,
    screenshot: &[u8],
) -> Result<String, String> {
    let credentials = &transport.credentials;
    let host = format!("bedrock-runtime.{}.amazonaws.com", transport.region);
    let encoded_model_id =
        url::form_urlencoded::byte_serialize(transport.model_id.as_bytes()).collect::<String>();
    let canonical_uri = format!("/model/{encoded_model_id}/converse");
    let url = format!("https://{host}{canonical_uri}");
    let body = json!({
        "system": [{ "text": SYSTEM_PROMPT }],
        "messages": [{
            "role": "user",
            "content": [
                { "text": prompt },
                {
                    "image": {
                        "format": "jpeg",
                        "source": { "bytes": BASE64.encode(screenshot) }
                    }
                }
            ]
        }]
    });
    let payload = serde_json::to_vec(&body)
        .map_err(|error| format!("Couldn't encode the vision request: {error}"))?;
    let amz_date = Utc::now().format("%Y%m%dT%H%M%SZ").to_string();
    let date_stamp = amz_date[..8].to_string();
    let mut headers = vec![
        ("content-type", "application/json".to_string()),
        ("host", host.clone()),
        ("x-amz-date", amz_date.clone()),
    ];
    if !credentials.session_token.is_empty() {
        headers.push(("x-amz-security-token", credentials.session_token.clone()));
    }
    headers.sort_by(|left, right| left.0.cmp(right.0));
    let signed_headers = headers
        .iter()
        .map(|(name, _)| *name)
        .collect::<Vec<_>>()
        .join(";");
    let canonical_headers = headers
        .iter()
        .map(|(name, value)| format!("{name}:{value}\n"))
        .collect::<String>();
    let payload_hash = hex(&Sha256::digest(&payload));
    let canonical_request =
        format!("POST\n{canonical_uri}\n\n{canonical_headers}\n{signed_headers}\n{payload_hash}");
    let credential_scope = format!("{date_stamp}/{}/bedrock/aws4_request", transport.region);
    let string_to_sign = format!(
        "AWS4-HMAC-SHA256\n{amz_date}\n{credential_scope}\n{}",
        hex(&Sha256::digest(canonical_request.as_bytes()))
    );
    let date_key = hmac(
        format!("AWS4{}", credentials.secret_access_key).as_bytes(),
        &date_stamp,
    );
    let region_key = hmac(&date_key, &transport.region);
    let service_key = hmac(&region_key, "bedrock");
    let signing_key = hmac(&service_key, "aws4_request");
    let signature = hex(&hmac(&signing_key, &string_to_sign));
    let authorization = format!(
        "AWS4-HMAC-SHA256 Credential={}/{credential_scope}, SignedHeaders={signed_headers}, Signature={signature}",
        credentials.access_key_id
    );
    let agent = http_agent()?;
    let mut request = agent
        .post(&url)
        .header("content-type", "application/json")
        .header("host", &host)
        .header("x-amz-date", &amz_date);
    if !credentials.session_token.is_empty() {
        request = request.header("x-amz-security-token", &credentials.session_token);
    }
    let mut response = request
        .header("authorization", authorization)
        .send(payload)
        .map_err(|error| format!("Couldn't reach Bedrock: {error}"))?;
    let status = response.status().as_u16();
    let body = response
        .body_mut()
        .read_to_string()
        .map_err(|error| format!("Couldn't read the Bedrock response: {error}"))?;
    let root = parse_http_response(status, body, "Bedrock")?;
    let text = root
        .get("output")
        .and_then(|output| output.get("message"))
        .and_then(|message| message.get("content"))
        .and_then(Value::as_array)
        .map(|content| {
            content
                .iter()
                .filter_map(|block| block.get("text").and_then(Value::as_str))
                .collect::<Vec<_>>()
                .join("\n")
        })
        .unwrap_or_default();
    if text.is_empty() {
        return Err("Bedrock returned no vision action.".to_string());
    }
    Ok(text)
}

fn http_agent() -> Result<ureq::Agent, String> {
    Ok(ureq::Agent::new_with_config(
        ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(120)))
            .build(),
    ))
}

fn parse_http_response(status: u16, body: String, provider: &str) -> Result<Value, String> {
    if !(200..300).contains(&status) {
        return Err(format!("{provider} HTTP {status}: {body}"));
    }
    serde_json::from_str(&body)
        .map_err(|error| format!("{provider} returned invalid JSON: {error}"))
}

fn hmac(key: &[u8], value: &str) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC accepts keys of any length");
    mac.update(value.as_bytes());
    mac.finalize().into_bytes().to_vec()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}
