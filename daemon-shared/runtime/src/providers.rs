use std::time::Duration;

use hmac::{Hmac, KeyInit, Mac};
use jiff::{Timestamp, ToSpan};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentTool {
    pub name: String,
    pub description: String,
    pub input_schema: Value,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ToolContent {
    Text(String),
    Image { base64: String, mime_type: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentToolCall {
    pub id: String,
    pub name: String,
    pub arguments: Value,
    pub thought_signature: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentToolResult {
    pub call_id: String,
    pub name: String,
    pub content: Vec<ToolContent>,
    pub is_error: bool,
}

impl AgentToolResult {
    pub fn text_output(&self) -> String {
        let text = self
            .content
            .iter()
            .filter_map(|content| match content {
                ToolContent::Text(text) => Some(text.clone()),
                ToolContent::Image { .. } => None,
            })
            .collect::<Vec<_>>()
            .join("\n");
        if !text.is_empty() {
            return text;
        }
        let image_count = self
            .content
            .iter()
            .filter(|content| matches!(content, ToolContent::Image { .. }))
            .count();
        if image_count > 0 {
            return format!("{image_count} image(s) returned");
        }
        String::new()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AgentMessage {
    User { text: String },
    UserContent { content: Vec<ToolContent> },
    Assistant { text: String },
    ToolCalls { calls: Vec<AgentToolCall> },
    ToolResults { results: Vec<AgentToolResult> },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ModelTurn {
    Message(String),
    ToolCalls(Vec<AgentToolCall>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderHttpRequest {
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderSession {
    pub session_id: String,
    pub provider: String,
    pub transport: ProviderTransport,
    pub expires_at: Timestamp,
}

impl ProviderSession {
    pub fn needs_refresh(&self, now: Timestamp) -> bool {
        self.expires_at <= now + 60.seconds()
    }

    pub fn provider_transport(&self) -> ProviderTransport {
        self.transport.clone()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProviderTransport {
    Aws(AwsTransport),
    Google(GoogleTransport),
    Azure(AzureTransport),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AwsTransport {
    pub region: String,
    pub model_id: String,
    pub access_key_id: String,
    pub secret_access_key: String,
    pub session_token: String,
    pub expires_at: Timestamp,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GoogleTransport {
    pub project_id: String,
    pub location: String,
    pub model_id: String,
    pub access_token: String,
    pub expires_at: Timestamp,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AzureTransport {
    pub endpoint: String,
    pub deployment: String,
    pub access_token: String,
    pub expires_at: Timestamp,
}

#[derive(Debug, Deserialize)]
struct ThinkingSessionEnvelope {
    #[serde(rename = "type")]
    kind: String,
    payload: Value,
}

#[derive(Debug, Deserialize)]
struct ThinkingSessionPayload {
    #[serde(rename = "sessionId")]
    session_id: String,
    provider: String,
    transport: ProviderTransportWire,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "type")]
enum ProviderTransportWire {
    #[serde(rename = "aws.bedrock")]
    AwsBedrock {
        region: String,
        #[serde(rename = "modelId")]
        model_id: String,
        credentials: AwsCredentialsWire,
    },
    #[serde(rename = "google.vertex")]
    GoogleVertex {
        #[serde(rename = "projectId")]
        project_id: String,
        location: String,
        #[serde(rename = "modelId")]
        model_id: String,
        #[serde(rename = "accessToken")]
        access_token: String,
        #[serde(rename = "expiresAt")]
        expires_at: Timestamp,
    },
    #[serde(rename = "azure.responses")]
    AzureResponses {
        endpoint: String,
        deployment: String,
        #[serde(rename = "accessToken")]
        access_token: String,
        #[serde(rename = "expiresAt")]
        expires_at: Timestamp,
    },
}

#[derive(Debug, Deserialize)]
struct AwsCredentialsWire {
    #[serde(rename = "accessKeyId")]
    access_key_id: String,
    #[serde(rename = "secretAccessKey")]
    secret_access_key: String,
    #[serde(rename = "sessionToken")]
    session_token: String,
    #[serde(rename = "expiresAt")]
    expires_at: Timestamp,
}

impl ProviderTransport {
    pub fn provider_name(&self) -> &'static str {
        match self {
            Self::Aws(_) => "Amazon Bedrock",
            Self::Google(_) => "Google Vertex",
            Self::Azure(_) => "Azure OpenAI",
        }
    }

    pub fn request(
        &self,
        messages: &[AgentMessage],
        tools: &[AgentTool],
        system_prompt: &str,
        now: Timestamp,
    ) -> Result<ProviderHttpRequest, String> {
        match self {
            Self::Aws(transport) => transport.request(messages, tools, system_prompt, now),
            Self::Google(transport) => transport.request(messages, tools, system_prompt),
            Self::Azure(transport) => transport.request(messages, tools, system_prompt),
        }
    }

    pub fn parse_turn(&self, body: &str) -> Result<ModelTurn, String> {
        match self {
            Self::Aws(_) => AwsTransport::parse_turn(body),
            Self::Google(_) => GoogleTransport::parse_turn(body),
            Self::Azure(_) => AzureTransport::parse_turn(body),
        }
    }
}

impl ProviderSession {
    pub fn from_response(body: &str) -> Result<Self, String> {
        let envelope: ThinkingSessionEnvelope = serde_json::from_str(body)
            .map_err(|error| format!("The thinking session response was invalid: {error}"))?;
        if envelope.kind == "thinking.session.failed" {
            let message = envelope
                .payload
                .get("error")
                .and_then(|error| error.get("message"))
                .and_then(Value::as_str)
                .unwrap_or("The thinking session could not be created.");
            return Err(message.to_string());
        }
        if envelope.kind != "thinking.session.created" {
            return Err(
                "The Agent Please service returned an unexpected thinking response.".to_string(),
            );
        }
        let payload: ThinkingSessionPayload = serde_json::from_value(envelope.payload)
            .map_err(|error| format!("The thinking session payload was invalid: {error}"))?;
        let (transport, expires_at) = match payload.transport {
            ProviderTransportWire::AwsBedrock {
                region,
                model_id,
                credentials,
            } => (
                ProviderTransport::Aws(AwsTransport {
                    region,
                    model_id,
                    access_key_id: credentials.access_key_id,
                    secret_access_key: credentials.secret_access_key,
                    session_token: credentials.session_token,
                    expires_at: credentials.expires_at,
                }),
                credentials.expires_at,
            ),
            ProviderTransportWire::GoogleVertex {
                project_id,
                location,
                model_id,
                access_token,
                expires_at,
            } => (
                ProviderTransport::Google(GoogleTransport {
                    project_id,
                    location,
                    model_id,
                    access_token,
                    expires_at,
                }),
                expires_at,
            ),
            ProviderTransportWire::AzureResponses {
                endpoint,
                deployment,
                access_token,
                expires_at,
            } => (
                ProviderTransport::Azure(AzureTransport {
                    endpoint,
                    deployment,
                    access_token,
                    expires_at,
                }),
                expires_at,
            ),
        };
        Ok(ProviderSession {
            session_id: payload.session_id,
            provider: payload.provider,
            transport,
            expires_at,
        })
    }
}

impl ProviderHttpRequest {
    pub fn send(&self, provider_name: &str) -> Result<String, String> {
        let agent = ureq::Agent::new_with_config(
            ureq::Agent::config_builder()
                .http_status_as_error(false)
                .timeout_global(Some(Duration::from_secs(300)))
                .build(),
        );
        let mut builder = agent.post(&self.url);
        for (name, value) in &self.headers {
            builder = builder.header(name, value);
        }
        let mut response = builder
            .send(&self.body)
            .map_err(|error| format!("Couldn't reach {provider_name}: {error}"))?;
        let status = response.status().as_u16();
        let body = response
            .body_mut()
            .read_to_string()
            .map_err(|error| format!("Couldn't read the {provider_name} response: {error}"))?;
        if !(200..300).contains(&status) {
            return Err(format!("{provider_name} HTTP {status}: {body}"));
        }
        Ok(body)
    }
}

impl AwsTransport {
    pub fn request(
        &self,
        messages: &[AgentMessage],
        tools: &[AgentTool],
        system_prompt: &str,
        now: Timestamp,
    ) -> Result<ProviderHttpRequest, String> {
        let transport = self;
        let mut body = json!({
            "system": [{ "text": system_prompt }],
            "messages": bedrock_messages(messages),
        });
        if !tools.is_empty() {
            body["toolConfig"] = json!({
                "tools": tools.iter().map(|tool| json!({
                    "toolSpec": {
                        "name": tool.name,
                        "description": tool.description,
                        "inputSchema": { "json": tool.input_schema },
                    }
                })).collect::<Vec<_>>(),
            });
        }
        let payload = serde_json::to_vec(&body)
            .map_err(|error| format!("Couldn't encode the Bedrock request: {error}"))?;
        let encoded_model_id =
            url::form_urlencoded::byte_serialize(transport.model_id.as_bytes()).collect::<String>();
        let canonical_uri = format!("/model/{encoded_model_id}/converse");
        let host = format!("bedrock-runtime.{}.amazonaws.com", transport.region);
        let url = format!("https://{host}{canonical_uri}");
        let amz_date = now.strftime("%Y%m%dT%H%M%SZ").to_string();
        let date_stamp = amz_date[..8].to_string();
        let mut headers = vec![
            ("content-type".to_string(), "application/json".to_string()),
            ("host".to_string(), host.clone()),
            ("x-amz-date".to_string(), amz_date.clone()),
        ];
        if !transport.session_token.is_empty() {
            headers.push((
                "x-amz-security-token".to_string(),
                transport.session_token.clone(),
            ));
        }
        headers.sort_by(|left, right| left.0.cmp(&right.0));
        let signed_headers = headers
            .iter()
            .map(|(name, _)| name.as_str())
            .collect::<Vec<_>>()
            .join(";");
        let canonical_headers = headers
            .iter()
            .map(|(name, value)| format!("{name}:{value}\n"))
            .collect::<String>();
        let payload_hash = hex(&Sha256::digest(&payload));
        let canonical_request = format!(
            "POST\n{canonical_uri}\n\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
        );
        let credential_scope = format!("{date_stamp}/{}/bedrock/aws4_request", transport.region);
        let string_to_sign = format!(
            "AWS4-HMAC-SHA256\n{amz_date}\n{credential_scope}\n{}",
            hex(&Sha256::digest(canonical_request.as_bytes()))
        );
        let date_key = hmac(
            format!("AWS4{}", transport.secret_access_key).as_bytes(),
            &date_stamp,
        );
        let region_key = hmac(&date_key, &transport.region);
        let service_key = hmac(&region_key, "bedrock");
        let signing_key = hmac(&service_key, "aws4_request");
        let signature = hex(&hmac(&signing_key, &string_to_sign));
        headers.push((
        "authorization".to_string(),
        format!(
            "AWS4-HMAC-SHA256 Credential={}/{credential_scope}, SignedHeaders={signed_headers}, Signature={signature}",
            transport.access_key_id
        ),
    ));
        Ok(ProviderHttpRequest {
            url,
            headers,
            body: payload,
        })
    }

    pub fn parse_turn(body: &str) -> Result<ModelTurn, String> {
        let root: Value = serde_json::from_str(body)
            .map_err(|error| format!("Bedrock returned invalid JSON: {error}"))?;
        let content = root
            .get("output")
            .and_then(|output| output.get("message"))
            .and_then(|message| message.get("content"))
            .and_then(Value::as_array)
            .ok_or_else(|| "Bedrock returned an unexpected response.".to_string())?;
        let mut texts = Vec::new();
        let mut calls = Vec::new();
        for block in content {
            if let Some(text) = block.get("text").and_then(Value::as_str) {
                texts.push(text.to_string());
            }
            if let Some(tool_use) = block.get("toolUse") {
                let id = tool_use
                    .get("toolUseId")
                    .and_then(Value::as_str)
                    .ok_or_else(|| "Bedrock returned a tool call without an id.".to_string())?;
                let name = tool_use
                    .get("name")
                    .and_then(Value::as_str)
                    .ok_or_else(|| "Bedrock returned a tool call without a name.".to_string())?;
                calls.push(AgentToolCall {
                    id: id.to_string(),
                    name: name.to_string(),
                    arguments: tool_use.get("input").cloned().unwrap_or_else(|| json!({})),
                    thought_signature: None,
                });
            }
        }
        if calls.is_empty() {
            Ok(ModelTurn::Message(texts.join("\n")))
        } else {
            Ok(ModelTurn::ToolCalls(calls))
        }
    }
}

impl GoogleTransport {
    pub fn request(
        &self,
        messages: &[AgentMessage],
        tools: &[AgentTool],
        system_prompt: &str,
    ) -> Result<ProviderHttpRequest, String> {
        let transport = self;
        let mut body = json!({
            "systemInstruction": { "parts": [{ "text": system_prompt }] },
            "contents": google_contents(messages),
        });
        if !tools.is_empty() {
            body["tools"] = json!([{
                "functionDeclarations": tools.iter().map(|tool| json!({
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": tool.input_schema,
                })).collect::<Vec<_>>(),
            }]);
        }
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
        Ok(ProviderHttpRequest {
            url,
            headers: vec![
                ("content-type".to_string(), "application/json".to_string()),
                (
                    "authorization".to_string(),
                    format!("Bearer {}", transport.access_token),
                ),
            ],
            body: serde_json::to_vec(&body)
                .map_err(|error| format!("Couldn't encode the Vertex request: {error}"))?,
        })
    }

    pub fn parse_turn(body: &str) -> Result<ModelTurn, String> {
        let root: Value = serde_json::from_str(body)
            .map_err(|error| format!("Vertex returned invalid JSON: {error}"))?;
        let parts = root
            .get("candidates")
            .and_then(Value::as_array)
            .and_then(|candidates| candidates.first())
            .and_then(|candidate| candidate.get("content"))
            .and_then(|content| content.get("parts"))
            .and_then(Value::as_array)
            .ok_or_else(|| "Vertex returned an unexpected response.".to_string())?;
        let mut texts = Vec::new();
        let mut calls = Vec::new();
        for (index, part) in parts.iter().enumerate() {
            if let Some(text) = part.get("text").and_then(Value::as_str) {
                texts.push(text.to_string());
            }
            if let Some(function_call) = part.get("functionCall") {
                let name = function_call
                    .get("name")
                    .and_then(Value::as_str)
                    .ok_or_else(|| "Vertex returned a function call without a name.".to_string())?;
                let thought_signature = part
                    .get("thoughtSignature")
                    .or_else(|| part.get("thought_signature"))
                    .or_else(|| function_call.get("thoughtSignature"))
                    .or_else(|| function_call.get("thought_signature"))
                    .and_then(Value::as_str)
                    .map(str::to_string);
                calls.push(AgentToolCall {
                    id: function_call
                        .get("id")
                        .and_then(Value::as_str)
                        .map(str::to_string)
                        .unwrap_or_else(|| format!("call_{index}")),
                    name: name.to_string(),
                    arguments: function_call
                        .get("args")
                        .cloned()
                        .unwrap_or_else(|| json!({})),
                    thought_signature,
                });
            }
        }
        if calls.is_empty() {
            Ok(ModelTurn::Message(texts.join("\n")))
        } else {
            Ok(ModelTurn::ToolCalls(calls))
        }
    }
}

impl AzureTransport {
    pub fn request(
        &self,
        messages: &[AgentMessage],
        tools: &[AgentTool],
        system_prompt: &str,
    ) -> Result<ProviderHttpRequest, String> {
        let transport = self;
        let mut body = json!({
            "model": transport.deployment,
            "instructions": system_prompt,
            "input": azure_input_items(messages),
        });
        if !tools.is_empty() {
            body["tools"] = json!(
                tools
                    .iter()
                    .map(|tool| json!({
                        "type": "function",
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.input_schema,
                    }))
                    .collect::<Vec<_>>()
            );
        }
        Ok(ProviderHttpRequest {
            url: format!("{}/responses", transport.endpoint.trim_end_matches('/')),
            headers: vec![
                ("content-type".to_string(), "application/json".to_string()),
                (
                    "authorization".to_string(),
                    format!("Bearer {}", transport.access_token),
                ),
            ],
            body: serde_json::to_vec(&body)
                .map_err(|error| format!("Couldn't encode the Azure request: {error}"))?,
        })
    }

    pub fn parse_turn(body: &str) -> Result<ModelTurn, String> {
        let root: Value = serde_json::from_str(body)
            .map_err(|error| format!("Azure returned invalid JSON: {error}"))?;
        let output = root
            .get("output")
            .and_then(Value::as_array)
            .ok_or_else(|| "Azure returned an unexpected response.".to_string())?;
        let mut texts = Vec::new();
        let mut calls = Vec::new();
        for item in output {
            match item.get("type").and_then(Value::as_str) {
                Some("function_call") => {
                    let call_id = item
                        .get("call_id")
                        .and_then(Value::as_str)
                        .ok_or_else(|| "Azure returned a tool call without an id.".to_string())?;
                    let name = item
                        .get("name")
                        .and_then(Value::as_str)
                        .ok_or_else(|| "Azure returned a tool call without a name.".to_string())?;
                    let arguments = item
                        .get("arguments")
                        .and_then(Value::as_str)
                        .unwrap_or("{}");
                    calls.push(AgentToolCall {
                        id: call_id.to_string(),
                        name: name.to_string(),
                        arguments: serde_json::from_str(arguments).unwrap_or_else(|_| json!({})),
                        thought_signature: None,
                    });
                }
                Some("message") => {
                    if let Some(content) = item.get("content").and_then(Value::as_array) {
                        for block in content {
                            if block.get("type").and_then(Value::as_str) == Some("output_text")
                                && let Some(text) = block.get("text").and_then(Value::as_str)
                            {
                                texts.push(text.to_string());
                            }
                        }
                    }
                }
                _ => {}
            }
        }
        if !calls.is_empty() {
            return Ok(ModelTurn::ToolCalls(calls));
        }
        if let Some(output_text) = root.get("output_text").and_then(Value::as_str) {
            return Ok(ModelTurn::Message(output_text.to_string()));
        }
        Ok(ModelTurn::Message(texts.join("\n")))
    }
}

fn bedrock_messages(messages: &[AgentMessage]) -> Vec<Value> {
    messages
        .iter()
        .map(|message| match message {
            AgentMessage::User { text } => json!({
                "role": "user",
                "content": [{ "text": text }],
            }),
            AgentMessage::UserContent { content } => json!({
                "role": "user",
                "content": content.iter().map(|item| match item {
                    ToolContent::Text(text) => json!({ "text": text }),
                    ToolContent::Image { base64, mime_type } => json!({
                        "image": {
                            "format": if mime_type == "image/png" { "png" } else { "jpeg" },
                            "source": { "bytes": base64 },
                        }
                    }),
                }).collect::<Vec<_>>(),
            }),
            AgentMessage::Assistant { text } => json!({
                "role": "assistant",
                "content": [{ "text": text }],
            }),
            AgentMessage::ToolCalls { calls } => json!({
                "role": "assistant",
                "content": calls.iter().map(|call| json!({
                    "toolUse": {
                        "toolUseId": call.id,
                        "name": call.name,
                        "input": call.arguments,
                    }
                })).collect::<Vec<_>>(),
            }),
            AgentMessage::ToolResults { results } => json!({
                "role": "user",
                "content": results.iter().map(|result| json!({
                    "toolResult": {
                        "toolUseId": result.call_id,
                        "status": if result.is_error { "error" } else { "success" },
                        "content": result.content.iter().map(|content| match content {
                            ToolContent::Text(text) => json!({ "text": text }),
                            ToolContent::Image { .. } => json!({
                                "text": "Image output was omitted because this model is text-only."
                            }),
                        }).collect::<Vec<_>>(),
                    }
                })).collect::<Vec<_>>(),
            }),
        })
        .collect()
}

fn google_contents(messages: &[AgentMessage]) -> Vec<Value> {
    messages
        .iter()
        .map(|message| match message {
            AgentMessage::User { text } => json!({
                "role": "user",
                "parts": [{ "text": text }],
            }),
            AgentMessage::UserContent { content } => json!({
                "role": "user",
                "parts": content.iter().map(|item| match item {
                    ToolContent::Text(text) => json!({ "text": text }),
                    ToolContent::Image { base64, mime_type } => json!({
                        "inlineData": {
                            "mimeType": mime_type,
                            "data": base64,
                        }
                    }),
                }).collect::<Vec<_>>(),
            }),
            AgentMessage::Assistant { text } => json!({
                "role": "model",
                "parts": [{ "text": text }],
            }),
            AgentMessage::ToolCalls { calls } => json!({
                "role": "model",
                "parts": calls.iter().map(|call| {
                    let mut part = json!({
                        "functionCall": {
                            "id": call.id,
                            "name": call.name,
                            "args": call.arguments,
                        }
                    });
                    if let Some(signature) = &call.thought_signature {
                        part["thoughtSignature"] = json!(signature);
                    }
                    part
                }).collect::<Vec<_>>(),
            }),
            AgentMessage::ToolResults { results } => json!({
                "role": "user",
                "parts": results.iter().map(|result| {
                    let text = result.content.iter().filter_map(|content| match content {
                        ToolContent::Text(text) => Some(text.clone()),
                        ToolContent::Image { .. } => None,
                    }).collect::<Vec<_>>().join("\n");
                    let mut response = json!({
                        "id": result.call_id,
                        "name": result.name,
                        "response": { "content": text },
                    });
                    let image_parts = result.content.iter().filter_map(|content| match content {
                        ToolContent::Image { base64, mime_type } => Some(json!({
                            "inlineData": { "mimeType": mime_type, "data": base64 }
                        })),
                        ToolContent::Text(_) => None,
                    }).collect::<Vec<_>>();
                    if !image_parts.is_empty() {
                        response["parts"] = json!(image_parts);
                    }
                    json!({ "functionResponse": response })
                }).collect::<Vec<_>>(),
            }),
        })
        .collect()
}

fn azure_input_items(messages: &[AgentMessage]) -> Vec<Value> {
    messages
        .iter()
        .flat_map(|message| match message {
            AgentMessage::User { text } => vec![json!({
                "role": "user",
                "content": [{ "type": "input_text", "text": text }],
            })],
            AgentMessage::UserContent { content } => vec![json!({
                "role": "user",
                "content": content.iter().map(|item| match item {
                    ToolContent::Text(text) => json!({
                        "type": "input_text",
                        "text": text,
                    }),
                    ToolContent::Image { base64, mime_type } => json!({
                        "type": "input_image",
                        "image_url": format!("data:{mime_type};base64,{base64}"),
                    }),
                }).collect::<Vec<_>>(),
            })],
            AgentMessage::Assistant { text } => vec![json!({
                "role": "assistant",
                "content": [{ "type": "output_text", "text": text }],
            })],
            AgentMessage::ToolCalls { calls } => calls
                .iter()
                .map(|call| {
                    json!({
                        "type": "function_call",
                        "call_id": call.id,
                        "name": call.name,
                        "arguments": serde_json::to_string(&call.arguments)
                            .unwrap_or_else(|_| "{}".to_string()),
                    })
                })
                .collect(),
            AgentMessage::ToolResults { results } => results
                .iter()
                .map(|result| {
                    let text = result
                        .content
                        .iter()
                        .filter_map(|content| match content {
                            ToolContent::Text(text) => Some(text.clone()),
                            ToolContent::Image { .. } => None,
                        })
                        .collect::<Vec<_>>()
                        .join("\n");
                    let has_images = result
                        .content
                        .iter()
                        .any(|content| matches!(content, ToolContent::Image { .. }));
                    let output = if has_images {
                        let mut items = Vec::new();
                        if !text.is_empty() {
                            items.push(json!({ "type": "input_text", "text": text }));
                        }
                        for content in &result.content {
                            if let ToolContent::Image { base64, mime_type } = content {
                                items.push(json!({
                                    "type": "input_image",
                                    "image_url": format!("data:{mime_type};base64,{base64}"),
                                }));
                            }
                        }
                        json!(items)
                    } else {
                        json!(text)
                    };
                    json!({
                        "type": "function_call_output",
                        "call_id": result.call_id,
                        "output": output,
                    })
                })
                .collect(),
        })
        .collect()
}

fn hmac(key: &[u8], value: &str) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC accepts keys of any length");
    mac.update(value.as_bytes());
    mac.finalize().into_bytes().to_vec()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_aws_thinking_session_and_expiry() {
        let session = ProviderSession::from_response(
            r#"{
                "type": "thinking.session.created",
                "payload": {
                    "sessionId": "session-1",
                    "provider": "amazon-glm",
                    "transport": {
                        "type": "aws.bedrock",
                        "region": "us-east-1",
                        "modelId": "zai-org/glm-5",
                        "credentials": {
                            "accessKeyId": "AKIA",
                            "secretAccessKey": "secret",
                            "sessionToken": "token",
                            "expiresAt": "2026-12-30T01:00:00Z"
                        }
                    }
                }
            }"#,
        )
        .unwrap();

        assert_eq!(session.session_id, "session-1");
        assert_eq!(session.provider, "amazon-glm");
        assert_eq!(
            session.expires_at,
            "2026-12-30T01:00:00Z".parse::<Timestamp>().unwrap()
        );
        let ProviderTransport::Aws(transport) = session.transport else {
            panic!("expected AWS transport");
        };
        assert_eq!(transport.region, "us-east-1");
        assert_eq!(transport.model_id, "zai-org/glm-5");
        assert_eq!(transport.access_key_id, "AKIA");
    }

    #[test]
    fn parses_google_and_azure_thinking_sessions() {
        let google = ProviderSession::from_response(
            r#"{
                "type": "thinking.session.created",
                "payload": {
                    "sessionId": "google-session",
                    "provider": "google-gemini-neon",
                    "transport": {
                        "type": "google.vertex",
                        "projectId": "project",
                        "location": "us-east5",
                        "modelId": "gemini-4-neon",
                        "accessToken": "access",
                        "expiresAt": "2026-12-30T01:00:00Z"
                    }
                }
            }"#,
        )
        .unwrap();
        assert!(matches!(google.transport, ProviderTransport::Google(_)));

        let azure = ProviderSession::from_response(
            r#"{
                "type": "thinking.session.created",
                "payload": {
                    "sessionId": "azure-session",
                    "provider": "azure-gpt-sol",
                    "transport": {
                        "type": "azure.responses",
                        "endpoint": "https://example.openai.azure.com",
                        "deployment": "gpt-6.2-sol",
                        "accessToken": "access",
                        "expiresAt": "2026-12-30T01:00:00Z"
                    }
                }
            }"#,
        )
        .unwrap();
        assert!(matches!(azure.transport, ProviderTransport::Azure(_)));
    }

    #[test]
    fn bedrock_request_is_signed_and_contains_tools() {
        let transport = AwsTransport {
            region: "us-east-1".to_string(),
            model_id: "zai-org/glm-5".to_string(),
            access_key_id: "AKIAEXAMPLE".to_string(),
            secret_access_key: "secret".to_string(),
            session_token: "session".to_string(),
            expires_at: "2026-12-30T01:00:00Z".parse().unwrap(),
        };
        let request = transport
            .request(
                &[AgentMessage::User {
                    text: "Hello".to_string(),
                }],
                &[AgentTool {
                    name: "search".to_string(),
                    description: "Search".to_string(),
                    input_schema: json!({ "type": "object" }),
                }],
                "system",
                "2026-12-30T00:00:00Z".parse().unwrap(),
            )
            .unwrap();

        assert_eq!(
            request.url,
            "https://bedrock-runtime.us-east-1.amazonaws.com/model/zai-org%2Fglm-5/converse"
        );
        assert!(
            request
                .headers
                .iter()
                .any(|(name, value)| { name == "x-amz-date" && value == "20261230T000000Z" })
        );
        let authorization = request
            .headers
            .iter()
            .find(|(name, _)| name == "authorization")
            .map(|(_, value)| value)
            .unwrap();
        assert!(authorization.contains(
            "AWS4-HMAC-SHA256 Credential=AKIAEXAMPLE/20261230/us-east-1/bedrock/aws4_request"
        ));
        assert!(
            authorization
                .contains("SignedHeaders=content-type;host;x-amz-date;x-amz-security-token")
        );
        let body: serde_json::Value = serde_json::from_slice(&request.body).unwrap();
        assert_eq!(body["messages"][0]["content"][0]["text"], "Hello");
        assert_eq!(body["toolConfig"]["tools"][0]["toolSpec"]["name"], "search");
    }

    #[test]
    fn parses_provider_tool_calls() {
        let bedrock = AwsTransport::parse_turn(
            r#"{
                "output": { "message": { "content": [
                    { "toolUse": { "toolUseId": "call-1", "name": "search", "input": { "query": "rust" } } }
                ] } }
            }"#,
        )
        .unwrap();
        assert!(matches!(bedrock, ModelTurn::ToolCalls(_)));

        let google = GoogleTransport::parse_turn(
            r#"{
                "candidates": [{ "content": { "parts": [
                    { "functionCall": { "id": "call-2", "name": "search", "args": { "query": "jiff" } }, "thoughtSignature": "sig" }
                ] } }]
            }"#,
        )
        .unwrap();
        let ModelTurn::ToolCalls(calls) = google else {
            panic!("expected tool calls");
        };
        assert_eq!(calls[0].thought_signature.as_deref(), Some("sig"));

        let azure = AzureTransport::parse_turn(
            r#"{
                "output": [
                    { "type": "function_call", "call_id": "call-3", "name": "search", "arguments": "{\"query\":\"rust\"}" }
                ]
            }"#,
        )
        .unwrap();
        assert!(matches!(azure, ModelTurn::ToolCalls(_)));
    }

    #[test]
    fn parses_provider_text_responses() {
        assert_eq!(
            AwsTransport::parse_turn(
                r#"{"output":{"message":{"content":[{"text":"one"},{"text":"two"}]}}}"#
            )
            .unwrap(),
            ModelTurn::Message("one\ntwo".to_string())
        );
        assert_eq!(
            GoogleTransport::parse_turn(
                r#"{"candidates":[{"content":{"parts":[{"text":"hello"}]}}]}"#
            )
            .unwrap(),
            ModelTurn::Message("hello".to_string())
        );
        assert_eq!(
            AzureTransport::parse_turn(r#"{"output_text":"azure text","output":[]}"#).unwrap(),
            ModelTurn::Message("azure text".to_string())
        );
    }
}
