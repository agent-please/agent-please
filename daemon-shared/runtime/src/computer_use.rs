use std::sync::Arc;

use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::local_tools::LocalToolExecutor;
use crate::owned_runtime::ToolExecutor;
use crate::providers::{AgentTool, AgentToolCall, AgentToolResult, ToolContent};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ComputerUseRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ComputerUseApp {
    pub process_id: u32,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ComputerUseElement {
    pub id: String,
    pub role: String,
    pub title: Option<String>,
    pub value: Option<String>,
    pub frame: Option<ComputerUseRect>,
    pub actions: Vec<String>,
    pub is_secure: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ComputerUseObservation {
    pub app: ComputerUseApp,
    pub window_title: Option<String>,
    pub focused_element_id: Option<String>,
    pub elements: Vec<ComputerUseElement>,
    #[serde(skip)]
    pub screenshot_jpeg: Option<Vec<u8>>,
    pub screenshot_size: Option<(u32, u32)>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ComputerUseAction {
    Press {
        element_id: String,
    },
    SetValue {
        element_id: String,
        value: String,
    },
    TypeText {
        text: String,
    },
    Key {
        key: String,
        #[serde(default)]
        modifiers: Vec<String>,
    },
    Scroll {
        direction: String,
        amount: i32,
    },
    ClickPoint {
        x: f64,
        y: f64,
    },
    OpenApplication {
        application_id: String,
    },
    OpenUrl {
        url: String,
    },
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct ComputerUseInput {
    pub action: ComputerUseAction,
    pub target_process_name: Option<String>,
    #[serde(default = "default_include_screenshot")]
    pub include_screenshot: bool,
}

fn default_include_screenshot() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ComputerUseObserveRequest {
    pub target_process_name: Option<String>,
    pub include_screenshot: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ComputerUseActionRequest {
    pub action: ComputerUseAction,
    pub target_process_name: Option<String>,
    pub include_screenshot: bool,
}

impl ComputerUseActionRequest {
    pub fn observation_request(&self) -> ComputerUseObserveRequest {
        ComputerUseObserveRequest {
            target_process_name: self.target_process_name.clone(),
            include_screenshot: self.include_screenshot,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum ComputerUseState {
    Idle,
    Observing {
        request: ComputerUseObserveRequest,
    },
    AwaitingConfirmation {
        request: ComputerUseActionRequest,
        reason: String,
    },
    Performing {
        request: ComputerUseActionRequest,
    },
    Completed {
        observation: ComputerUseObservation,
    },
    Failed {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq)]
pub enum ComputerUseEvent {
    ObservationRequested(ComputerUseObserveRequest),
    ActionRequested(ComputerUseActionRequest),
    ObservationReceived(ComputerUseObservation),
    ObservationFailed { message: String },
    ConfirmationApproved,
    ConfirmationDenied,
    ActionCompleted,
    ActionFailed { message: String },
}

#[derive(Debug, Clone, PartialEq)]
pub enum ComputerUseEffect {
    Observe(ComputerUseObserveRequest),
    Perform(ComputerUseActionRequest),
}

#[derive(Debug, Clone, PartialEq)]
pub struct ComputerUseTransition {
    pub state: ComputerUseState,
    pub effects: Vec<ComputerUseEffect>,
}

pub struct ComputerUseMachine;

impl ComputerUseMachine {
    pub fn start(event: ComputerUseEvent) -> ComputerUseTransition {
        Self::transition(&ComputerUseState::Idle, event)
    }

    pub fn transition(state: &ComputerUseState, event: ComputerUseEvent) -> ComputerUseTransition {
        match state {
            ComputerUseState::Completed { .. } | ComputerUseState::Failed { .. } => {
                return ComputerUseTransition {
                    state: state.clone(),
                    effects: Vec::new(),
                };
            }
            _ => {}
        }
        match (state, event) {
            (ComputerUseState::Idle, ComputerUseEvent::ObservationRequested(request)) => {
                ComputerUseTransition {
                    state: ComputerUseState::Observing {
                        request: request.clone(),
                    },
                    effects: vec![ComputerUseEffect::Observe(request)],
                }
            }
            (ComputerUseState::Idle, ComputerUseEvent::ActionRequested(request)) => {
                ComputerUseTransition {
                    state: ComputerUseState::Performing {
                        request: request.clone(),
                    },
                    effects: vec![ComputerUseEffect::Perform(request)],
                }
            }
            (
                ComputerUseState::Observing { .. },
                ComputerUseEvent::ObservationReceived(observation),
            ) => ComputerUseTransition {
                state: ComputerUseState::Completed { observation },
                effects: Vec::new(),
            },
            (
                ComputerUseState::Observing { .. },
                ComputerUseEvent::ObservationFailed { message },
            ) => ComputerUseTransition {
                state: ComputerUseState::Failed { message },
                effects: Vec::new(),
            },
            (ComputerUseState::Performing { request }, ComputerUseEvent::ConfirmationApproved) => {
                ComputerUseTransition {
                    state: ComputerUseState::Performing {
                        request: request.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (ComputerUseState::Performing { .. }, ComputerUseEvent::ConfirmationDenied) => {
                ComputerUseTransition {
                    state: ComputerUseState::Failed {
                        message: "The user stopped the desktop action.".to_string(),
                    },
                    effects: Vec::new(),
                }
            }
            (ComputerUseState::Performing { request }, ComputerUseEvent::ActionCompleted) => {
                let observation_request = request.observation_request();
                ComputerUseTransition {
                    state: ComputerUseState::Observing {
                        request: observation_request.clone(),
                    },
                    effects: vec![ComputerUseEffect::Observe(observation_request)],
                }
            }
            (ComputerUseState::Performing { .. }, ComputerUseEvent::ActionFailed { message }) => {
                ComputerUseTransition {
                    state: ComputerUseState::Failed { message },
                    effects: Vec::new(),
                }
            }
            (state, _) => ComputerUseTransition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }
}

pub trait ComputerUsePlatform: Send + Sync {
    fn desktop_available(&self) -> bool;
    fn observe(
        &self,
        request: &ComputerUseObserveRequest,
    ) -> Result<ComputerUseObservation, String>;
    fn perform(&self, action: &ComputerUseAction) -> Result<(), String>;
}

pub struct ComputerUseToolExecutor<Platform: ComputerUsePlatform> {
    local: LocalToolExecutor,
    platform: Platform,
}

impl<Platform: ComputerUsePlatform> ComputerUseToolExecutor<Platform> {
    pub fn new(local: LocalToolExecutor, platform: Platform) -> Self {
        Self { local, platform }
    }

    fn observe(&self, call: &AgentToolCall) -> AgentToolResult {
        let request = ComputerUseObserveRequest {
            target_process_name: call
                .arguments
                .get("target_process_name")
                .and_then(Value::as_str)
                .map(str::to_string),
            include_screenshot: call
                .arguments
                .get("include_screenshot")
                .and_then(Value::as_bool)
                .unwrap_or(true),
        };
        self.run_machine(call, ComputerUseEvent::ObservationRequested(request))
    }

    fn control(&self, call: &AgentToolCall) -> AgentToolResult {
        match computer_use_input(&call.arguments) {
            Ok(input) => {
                let request = ComputerUseActionRequest {
                    action: input.action,
                    target_process_name: input.target_process_name,
                    include_screenshot: input.include_screenshot,
                };
                self.run_machine(call, ComputerUseEvent::ActionRequested(request))
            }
            Err(message) => error_result(call, &message),
        }
    }

    fn run_machine(&self, call: &AgentToolCall, event: ComputerUseEvent) -> AgentToolResult {
        let mut transition = ComputerUseMachine::start(event);
        loop {
            if transition.effects.is_empty() {
                return match transition.state {
                    ComputerUseState::Completed { observation } => {
                        computer_use_result(call, observation)
                    }
                    ComputerUseState::Failed { message } => error_result(call, &message),
                    _ => error_result(call, "The computer action ended unexpectedly."),
                };
            }
            let effect = transition.effects.remove(0);
            let event = match effect {
                ComputerUseEffect::Observe(request) => match self.platform.observe(&request) {
                    Ok(observation) => ComputerUseEvent::ObservationReceived(observation),
                    Err(message) => ComputerUseEvent::ObservationFailed { message },
                },
                ComputerUseEffect::Perform(request) => {
                    match self.platform.perform(&request.action) {
                        Ok(()) => ComputerUseEvent::ActionCompleted,
                        Err(message) => ComputerUseEvent::ActionFailed { message },
                    }
                }
            };
            transition = ComputerUseMachine::transition(&transition.state, event);
        }
    }
}

impl<Platform: ComputerUsePlatform> ToolExecutor for ComputerUseToolExecutor<Platform> {
    fn tools(&self) -> Vec<AgentTool> {
        let mut tools = self.local.tools();
        if self.platform.desktop_available() {
            tools.extend(computer_use_tools());
        }
        tools
    }

    fn execute(&self, call: &AgentToolCall) -> AgentToolResult {
        match call.name.as_str() {
            "observe_screen" | "control_computer" if !self.platform.desktop_available() => {
                error_result(
                    call,
                    "No graphical desktop session is available on this device.",
                )
            }
            "observe_screen" => self.observe(call),
            "control_computer" => self.control(call),
            _ => self.local.execute(call),
        }
    }
}

fn error_result(call: &AgentToolCall, message: &str) -> AgentToolResult {
    AgentToolResult {
        call_id: call.id.clone(),
        name: call.name.clone(),
        content: vec![ToolContent::Text(message.to_string())],
        is_error: true,
    }
}

pub fn computer_use_executor<Platform: ComputerUsePlatform + 'static>(
    local: LocalToolExecutor,
    platform: Platform,
) -> Arc<dyn ToolExecutor> {
    Arc::new(ComputerUseToolExecutor::new(local, platform))
}

pub fn computer_use_tools() -> Vec<AgentTool> {
    let action_schema = json!({
        "type": "object",
        "required": ["type"],
        "properties": {
            "type": {
                "type": "string",
                "enum": [
                    "press",
                    "set_value",
                    "type_text",
                    "key",
                    "scroll",
                    "click_point",
                    "open_application",
                    "open_url"
                ]
            },
            "element_id": { "type": "string" },
            "value": { "type": "string" },
            "text": { "type": "string" },
            "key": { "type": "string" },
            "modifiers": {
                "type": "array",
                "items": { "type": "string" }
            },
            "direction": {
                "type": "string",
                "enum": ["up", "down", "left", "right"]
            },
            "amount": { "type": "integer", "minimum": 1 },
            "x": { "type": "number" },
            "y": { "type": "number" },
            "application_id": { "type": "string" },
            "url": { "type": "string" }
        }
    });
    vec![
        AgentTool {
            name: "observe_screen".to_string(),
            description: "Inspect the active application's accessibility tree and capture a screenshot. Use this before choosing a computer action.".to_string(),
            input_schema: json!({
                "type": "object",
                "properties": {
                    "target_process_name": { "type": "string" },
                    "include_screenshot": { "type": "boolean" }
                }
            }),
        },
        AgentTool {
            name: "control_computer".to_string(),
            description: "Perform one mouse, keyboard, or application action with the current user's permissions, then return the updated screen observation. The user has granted access for this device. Have the user handle credentials and biometric prompts directly.".to_string(),
            input_schema: json!({
                "type": "object",
                "required": ["action"],
                "properties": {
                    "action": action_schema,
                    "target_process_name": { "type": "string" },
                    "include_screenshot": { "type": "boolean" }
                }
            }),
        },
    ]
}

pub fn computer_use_input(arguments: &Value) -> Result<ComputerUseInput, String> {
    serde_json::from_value(arguments.clone())
        .map_err(|error| format!("The computer action is invalid: {error}"))
}

pub fn computer_use_result(
    call: &AgentToolCall,
    observation: ComputerUseObservation,
) -> AgentToolResult {
    let mut content = vec![ToolContent::Text(
        serde_json::to_string(&observation).unwrap_or_else(|error| {
            format!("{{\"error\":\"the observation could not be encoded: {error}\"}}")
        }),
    )];
    if let Some(screenshot) = observation.screenshot_jpeg {
        content.push(ToolContent::Image {
            base64: base64::engine::general_purpose::STANDARD.encode(screenshot),
            mime_type: "image/jpeg".to_string(),
        });
    }
    AgentToolResult {
        call_id: call.id.clone(),
        name: call.name.clone(),
        content,
        is_error: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn headless_mode_keeps_shell_and_file_tools_but_omits_desktop_control() {
        struct UnusedDesktop;

        impl ComputerUsePlatform for UnusedDesktop {
            fn desktop_available(&self) -> bool {
                false
            }

            fn observe(
                &self,
                _: &ComputerUseObserveRequest,
            ) -> Result<ComputerUseObservation, String> {
                panic!("headless mode must not access the desktop")
            }

            fn perform(&self, _: &ComputerUseAction) -> Result<(), String> {
                panic!("headless mode must not access the desktop")
            }
        }

        let executor = ComputerUseToolExecutor::new(
            LocalToolExecutor::new("unused-shell".to_string(), "unused-argument".to_string()),
            UnusedDesktop,
        );
        let tools = executor.tools();
        assert!(tools.iter().any(|tool| tool.name == "read_file"));
        assert!(tools.iter().any(|tool| tool.name == "run_command"));
        assert!(!tools.iter().any(|tool| tool.name == "control_computer"));
        let result = executor.execute(&AgentToolCall {
            id: "desktop-call".to_string(),
            name: "control_computer".to_string(),
            arguments: json!({"action": {"type": "key", "key": "return"}}),
            thought_signature: None,
        });
        assert!(result.is_error);
        assert_eq!(
            result.text_output(),
            "No graphical desktop session is available on this device."
        );
    }

    #[test]
    fn approved_device_input_executes_without_an_extra_prompt() {
        let input = computer_use_input(&json!({
            "action": { "type": "click_point", "x": 12.5, "y": 40.0 },
            "include_screenshot": false
        }))
        .unwrap();
        let request = ComputerUseActionRequest {
            action: input.action,
            target_process_name: input.target_process_name,
            include_screenshot: input.include_screenshot,
        };
        let pending = ComputerUseMachine::start(ComputerUseEvent::ActionRequested(request.clone()));
        assert!(matches!(pending.state, ComputerUseState::Performing { .. }));
        assert_eq!(
            pending.effects,
            vec![ComputerUseEffect::Perform(request.clone())]
        );

        let performed =
            ComputerUseMachine::transition(&pending.state, ComputerUseEvent::ActionCompleted);
        assert_eq!(
            performed.effects,
            vec![ComputerUseEffect::Observe(request.observation_request())]
        );
    }

    #[test]
    fn parses_action_input_with_a_screenshot_by_default() {
        let input = computer_use_input(&json!({
            "action": {
                "type": "key",
                "key": "return",
                "modifiers": ["command"]
            }
        }))
        .unwrap();

        assert_eq!(
            input.action,
            ComputerUseAction::Key {
                key: "return".to_string(),
                modifiers: vec!["command".to_string()],
            }
        );
        assert!(input.include_screenshot);
    }

    #[test]
    fn parses_pointer_and_text_actions() {
        let pointer = computer_use_input(&json!({
            "action": { "type": "click_point", "x": 12.5, "y": 40.0 },
            "include_screenshot": false
        }))
        .unwrap();
        assert_eq!(
            pointer.action,
            ComputerUseAction::ClickPoint { x: 12.5, y: 40.0 }
        );
        assert!(!pointer.include_screenshot);

        let text = computer_use_input(&json!({
            "action": { "type": "type_text", "text": "hello" }
        }))
        .unwrap();
        assert_eq!(
            text.action,
            ComputerUseAction::TypeText {
                text: "hello".to_string()
            }
        );
    }

    #[test]
    fn observation_json_excludes_screenshot_bytes_but_result_adds_an_image() {
        let call = AgentToolCall {
            id: "call-1".to_string(),
            name: "observe_screen".to_string(),
            arguments: json!({}),
            thought_signature: None,
        };
        let observation = ComputerUseObservation {
            app: ComputerUseApp {
                process_id: 42,
                name: "Editor".to_string(),
            },
            window_title: Some("README.md".to_string()),
            focused_element_id: Some("0.1".to_string()),
            elements: vec![ComputerUseElement {
                id: "0.1".to_string(),
                role: "text".to_string(),
                title: None,
                value: Some("hello".to_string()),
                frame: Some(ComputerUseRect {
                    x: 0.0,
                    y: 0.0,
                    width: 100.0,
                    height: 20.0,
                }),
                actions: vec!["SetValue".to_string()],
                is_secure: false,
            }],
            screenshot_jpeg: Some(vec![0xff, 0xd8, 0xff, 0xd9]),
            screenshot_size: Some((100, 20)),
        };

        let encoded = serde_json::to_value(&observation).unwrap();
        assert!(encoded.get("screenshot_jpeg").is_none());
        let result = computer_use_result(&call, observation);
        assert!(!result.is_error);
        assert!(matches!(
            result.content.as_slice(),
            [ToolContent::Text(_), ToolContent::Image { mime_type, .. }] if mime_type == "image/jpeg"
        ));
    }

    #[test]
    fn invalid_action_is_rejected() {
        let error = computer_use_input(&json!({
            "action": { "type": "click_point", "x": "left" }
        }))
        .unwrap_err();
        assert!(error.contains("The computer action is invalid"));
    }
}
