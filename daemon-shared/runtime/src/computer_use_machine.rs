use std::sync::{Arc, Mutex};

use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::local_tools::LocalToolExecutor;
use crate::owned_runtime::ToolExecutor;
use crate::providers::{AgentTool, AgentToolCall, AgentToolResult, ToolContent};

const PERMISSION_POLL_ATTEMPTS: u32 = 120;
const PERMISSION_POLL_INTERVAL_MILLISECONDS: u64 = 500;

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ComputerUsePermission {
    Accessibility,
    ScreenRecording,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ComputerUseRequest {
    Observe(ComputerUseObserveRequest),
    Perform(ComputerUseActionRequest),
}

impl ComputerUseRequest {
    fn required_permissions(&self) -> Vec<ComputerUsePermission> {
        let include_screenshot = match self {
            Self::Observe(request) => request.include_screenshot,
            Self::Perform(request) => request.include_screenshot,
        };
        let mut permissions = vec![ComputerUsePermission::Accessibility];
        if include_screenshot {
            permissions.push(ComputerUsePermission::ScreenRecording);
        }
        permissions
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ComputerUseContext {
    pub prompted_permissions: Vec<ComputerUsePermission>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ComputerUseState {
    Idle,
    CheckingPermission {
        request: ComputerUseRequest,
        permission: ComputerUsePermission,
        remaining_permissions: Vec<ComputerUsePermission>,
    },
    AwaitingPermissionRationale {
        request: ComputerUseRequest,
        permission: ComputerUsePermission,
        remaining_permissions: Vec<ComputerUsePermission>,
    },
    AwaitingSystemPermission {
        request: ComputerUseRequest,
        permission: ComputerUsePermission,
        remaining_permissions: Vec<ComputerUsePermission>,
    },
    AwaitingPermissionGrant {
        request: ComputerUseRequest,
        permission: ComputerUsePermission,
        remaining_permissions: Vec<ComputerUsePermission>,
        poll_attempts_remaining: u32,
    },
    Observing {
        request: ComputerUseObserveRequest,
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
    PermissionStatus {
        permission: ComputerUsePermission,
        granted: bool,
    },
    PermissionRationaleAccepted,
    PermissionRationaleDismissed,
    SystemPermissionResolved {
        permission: ComputerUsePermission,
        granted: bool,
    },
    ObservationReceived(ComputerUseObservation),
    ObservationFailed {
        message: String,
    },
    ActionCompleted,
    ActionFailed {
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq)]
pub enum ComputerUseEffect {
    CheckPermission {
        permission: ComputerUsePermission,
    },
    ShowPermissionRationale {
        permission: ComputerUsePermission,
        title: String,
        message: String,
    },
    RequestSystemPermission {
        permission: ComputerUsePermission,
    },
    WaitForPermission {
        permission: ComputerUsePermission,
        delay_milliseconds: u64,
    },
    Observe(ComputerUseObserveRequest),
    Perform(ComputerUseActionRequest),
}

#[derive(Debug, Clone, PartialEq)]
pub struct ComputerUseTransition {
    pub state: ComputerUseState,
    pub context: ComputerUseContext,
    pub effects: Vec<ComputerUseEffect>,
}

pub struct ComputerUseMachine;

impl ComputerUseMachine {
    pub fn start(event: ComputerUseEvent, context: &ComputerUseContext) -> ComputerUseTransition {
        Self::transition(&ComputerUseState::Idle, event, context)
    }

    pub fn transition(
        state: &ComputerUseState,
        event: ComputerUseEvent,
        context: &ComputerUseContext,
    ) -> ComputerUseTransition {
        let mut next_context = context.clone();
        if matches!(
            state,
            ComputerUseState::Completed { .. } | ComputerUseState::Failed { .. }
        ) {
            return ComputerUseTransition {
                state: state.clone(),
                context: next_context,
                effects: Vec::new(),
            };
        }
        match (state, event) {
            (ComputerUseState::Idle, ComputerUseEvent::ObservationRequested(request)) => {
                let request = ComputerUseRequest::Observe(request);
                let mut permissions = request.required_permissions();
                let permission = permissions.remove(0);
                ComputerUseTransition {
                    state: ComputerUseState::CheckingPermission {
                        request,
                        permission,
                        remaining_permissions: permissions,
                    },
                    context: next_context,
                    effects: vec![ComputerUseEffect::CheckPermission { permission }],
                }
            }
            (ComputerUseState::Idle, ComputerUseEvent::ActionRequested(request)) => {
                let request = ComputerUseRequest::Perform(request);
                let mut permissions = request.required_permissions();
                let permission = permissions.remove(0);
                ComputerUseTransition {
                    state: ComputerUseState::CheckingPermission {
                        request,
                        permission,
                        remaining_permissions: permissions,
                    },
                    context: next_context,
                    effects: vec![ComputerUseEffect::CheckPermission { permission }],
                }
            }
            (
                ComputerUseState::CheckingPermission {
                    request,
                    permission,
                    remaining_permissions,
                },
                ComputerUseEvent::PermissionStatus {
                    permission: event_permission,
                    granted: true,
                },
            )
            | (
                ComputerUseState::AwaitingSystemPermission {
                    request,
                    permission,
                    remaining_permissions,
                },
                ComputerUseEvent::SystemPermissionResolved {
                    permission: event_permission,
                    granted: true,
                },
            )
            | (
                ComputerUseState::AwaitingPermissionGrant {
                    request,
                    permission,
                    remaining_permissions,
                    ..
                },
                ComputerUseEvent::PermissionStatus {
                    permission: event_permission,
                    granted: true,
                },
            ) if *permission == event_permission => {
                if let Some((next_permission, remaining)) = remaining_permissions.split_first() {
                    ComputerUseTransition {
                        state: ComputerUseState::CheckingPermission {
                            request: request.clone(),
                            permission: *next_permission,
                            remaining_permissions: remaining.to_vec(),
                        },
                        context: next_context,
                        effects: vec![ComputerUseEffect::CheckPermission {
                            permission: *next_permission,
                        }],
                    }
                } else {
                    match request {
                        ComputerUseRequest::Observe(observe_request) => ComputerUseTransition {
                            state: ComputerUseState::Observing {
                                request: observe_request.clone(),
                            },
                            context: next_context,
                            effects: vec![ComputerUseEffect::Observe(observe_request.clone())],
                        },
                        ComputerUseRequest::Perform(action_request) => ComputerUseTransition {
                            state: ComputerUseState::Performing {
                                request: action_request.clone(),
                            },
                            context: next_context,
                            effects: vec![ComputerUseEffect::Perform(action_request.clone())],
                        },
                    }
                }
            }
            (
                ComputerUseState::CheckingPermission {
                    request,
                    permission,
                    remaining_permissions,
                },
                ComputerUseEvent::PermissionStatus {
                    permission: event_permission,
                    granted: false,
                },
            ) if *permission == event_permission => {
                if next_context.prompted_permissions.contains(permission) {
                    let message = match permission {
                        ComputerUsePermission::Accessibility => "Accessibility permission is required. Grant agent-please-macos-daemon access in System Settings → Privacy & Security → Accessibility, then retry the task.",
                        ComputerUsePermission::ScreenRecording => "Screen Recording permission is required. Grant agent-please-macos-daemon access in System Settings → Privacy & Security → Screen & System Audio Recording, then restart the daemon and retry the task.",
                    };
                    ComputerUseTransition {
                        state: ComputerUseState::Failed {
                            message: message.to_string(),
                        },
                        context: next_context,
                        effects: Vec::new(),
                    }
                } else {
                    next_context.prompted_permissions.push(*permission);
                    let (title, message) = match permission {
                        ComputerUsePermission::Accessibility => (
                            "Agent Please needs Accessibility access",
                            "To read the interface and click or type in the app you're working in, allow Agent Please in System Settings → Privacy & Security → Accessibility. macOS will ask you to confirm next.",
                        ),
                        ComputerUsePermission::ScreenRecording => (
                            "Agent Please needs Screen Recording access",
                            "To capture screenshots so the agent can see the app you're working in, allow Agent Please in System Settings → Privacy & Security → Screen & System Audio Recording. macOS will ask you to confirm next.",
                        ),
                    };
                    ComputerUseTransition {
                        state: ComputerUseState::AwaitingPermissionRationale {
                            request: request.clone(),
                            permission: *permission,
                            remaining_permissions: remaining_permissions.clone(),
                        },
                        context: next_context,
                        effects: vec![ComputerUseEffect::ShowPermissionRationale {
                            permission: *permission,
                            title: title.to_string(),
                            message: message.to_string(),
                        }],
                    }
                }
            }
            (
                ComputerUseState::AwaitingSystemPermission {
                    request,
                    permission,
                    remaining_permissions,
                },
                ComputerUseEvent::SystemPermissionResolved {
                    permission: event_permission,
                    granted: false,
                },
            ) if *permission == event_permission => ComputerUseTransition {
                state: ComputerUseState::AwaitingPermissionGrant {
                    request: request.clone(),
                    permission: *permission,
                    remaining_permissions: remaining_permissions.clone(),
                    poll_attempts_remaining: PERMISSION_POLL_ATTEMPTS,
                },
                context: next_context,
                effects: vec![ComputerUseEffect::WaitForPermission {
                    permission: *permission,
                    delay_milliseconds: PERMISSION_POLL_INTERVAL_MILLISECONDS,
                }],
            },
            (
                ComputerUseState::AwaitingPermissionGrant {
                    request,
                    permission,
                    remaining_permissions,
                    poll_attempts_remaining,
                },
                ComputerUseEvent::PermissionStatus {
                    permission: event_permission,
                    granted: false,
                },
            ) if *permission == event_permission => {
                if *poll_attempts_remaining > 1 {
                    ComputerUseTransition {
                        state: ComputerUseState::AwaitingPermissionGrant {
                            request: request.clone(),
                            permission: *permission,
                            remaining_permissions: remaining_permissions.clone(),
                            poll_attempts_remaining: *poll_attempts_remaining - 1,
                        },
                        context: next_context,
                        effects: vec![ComputerUseEffect::WaitForPermission {
                            permission: *permission,
                            delay_milliseconds: PERMISSION_POLL_INTERVAL_MILLISECONDS,
                        }],
                    }
                } else {
                    let message = match permission {
                        ComputerUsePermission::Accessibility => "Accessibility permission is required. Grant agent-please-macos-daemon access in System Settings → Privacy & Security → Accessibility, then retry the task.",
                        ComputerUsePermission::ScreenRecording => "Screen Recording permission is required. Grant agent-please-macos-daemon access in System Settings → Privacy & Security → Screen & System Audio Recording, then restart the daemon and retry the task.",
                    };
                    ComputerUseTransition {
                        state: ComputerUseState::Failed {
                            message: message.to_string(),
                        },
                        context: next_context,
                        effects: Vec::new(),
                    }
                }
            }
            (
                ComputerUseState::AwaitingPermissionRationale {
                    request,
                    permission,
                    remaining_permissions,
                },
                ComputerUseEvent::PermissionRationaleAccepted,
            ) => ComputerUseTransition {
                state: ComputerUseState::AwaitingSystemPermission {
                    request: request.clone(),
                    permission: *permission,
                    remaining_permissions: remaining_permissions.clone(),
                },
                context: next_context,
                effects: vec![ComputerUseEffect::RequestSystemPermission {
                    permission: *permission,
                }],
            },
            (
                ComputerUseState::AwaitingPermissionRationale { .. },
                ComputerUseEvent::PermissionRationaleDismissed,
            ) => ComputerUseTransition {
                state: ComputerUseState::Failed {
                    message: "The permission request was dismissed. Grant access in System Settings → Privacy & Security, then retry the task.".to_string(),
                },
                context: next_context,
                effects: Vec::new(),
            },
            (
                ComputerUseState::Observing { request },
                ComputerUseEvent::ObservationReceived(observation),
            ) => {
                if let Some(target) = &request.target_process_name
                    && !observation
                        .app
                        .name
                        .to_lowercase()
                        .contains(&target.to_lowercase())
                {
                    ComputerUseTransition {
                        state: ComputerUseState::Failed {
                            message: format!("{target} is not the active application."),
                        },
                        context: next_context,
                        effects: Vec::new(),
                    }
                } else {
                    ComputerUseTransition {
                        state: ComputerUseState::Completed { observation },
                        context: next_context,
                        effects: Vec::new(),
                    }
                }
            }
            (
                ComputerUseState::Observing { .. },
                ComputerUseEvent::ObservationFailed { message },
            ) => ComputerUseTransition {
                state: ComputerUseState::Failed { message },
                context: next_context,
                effects: Vec::new(),
            },
            (ComputerUseState::Performing { request }, ComputerUseEvent::ActionCompleted) => {
                let observation_request = request.observation_request();
                ComputerUseTransition {
                    state: ComputerUseState::Observing {
                        request: observation_request.clone(),
                    },
                    context: next_context,
                    effects: vec![ComputerUseEffect::Observe(observation_request)],
                }
            }
            (ComputerUseState::Performing { .. }, ComputerUseEvent::ActionFailed { message }) => {
                ComputerUseTransition {
                    state: ComputerUseState::Failed { message },
                    context: next_context,
                    effects: Vec::new(),
                }
            }
            (state, _) => ComputerUseTransition {
                state: state.clone(),
                context: next_context,
                effects: Vec::new(),
            },
        }
    }
}

pub trait ComputerUsePlatform: Send + Sync {
    fn desktop_available(&self) -> bool;
    fn check_permission(&self, _permission: ComputerUsePermission) -> bool {
        true
    }
    fn show_permission_rationale(&self, _title: &str, _message: &str) -> bool {
        true
    }
    fn request_permission(&self, _permission: ComputerUsePermission) -> bool {
        true
    }
    fn observe(
        &self,
        request: &ComputerUseObserveRequest,
    ) -> Result<ComputerUseObservation, String>;
    fn perform(&self, action: &ComputerUseAction) -> Result<(), String>;
}

pub struct ComputerUseToolExecutor<Platform: ComputerUsePlatform> {
    local: LocalToolExecutor,
    platform: Platform,
    context: Mutex<ComputerUseContext>,
}

impl<Platform: ComputerUsePlatform> ComputerUseToolExecutor<Platform> {
    pub fn new(local: LocalToolExecutor, platform: Platform) -> Self {
        Self {
            local,
            platform,
            context: Mutex::new(ComputerUseContext::default()),
        }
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
        let mut context = self
            .context
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let mut transition = ComputerUseMachine::start(event, &context);
        loop {
            if transition.effects.is_empty() {
                let ComputerUseTransition {
                    state,
                    context: next_context,
                    ..
                } = transition;
                *context = next_context;
                return match state {
                    ComputerUseState::Completed { observation } => {
                        computer_use_result(call, observation)
                    }
                    ComputerUseState::Failed { message } => error_result(call, &message),
                    _ => error_result(call, "The computer action ended unexpectedly."),
                };
            }
            let effect = transition.effects.remove(0);
            let event = match effect {
                ComputerUseEffect::CheckPermission { permission } => {
                    ComputerUseEvent::PermissionStatus {
                        permission,
                        granted: self.platform.check_permission(permission),
                    }
                }
                ComputerUseEffect::ShowPermissionRationale { title, message, .. } => {
                    if self.platform.show_permission_rationale(&title, &message) {
                        ComputerUseEvent::PermissionRationaleAccepted
                    } else {
                        ComputerUseEvent::PermissionRationaleDismissed
                    }
                }
                ComputerUseEffect::RequestSystemPermission { permission } => {
                    ComputerUseEvent::SystemPermissionResolved {
                        permission,
                        granted: self.platform.request_permission(permission),
                    }
                }
                ComputerUseEffect::WaitForPermission {
                    permission,
                    delay_milliseconds,
                } => {
                    std::thread::sleep(std::time::Duration::from_millis(delay_milliseconds));
                    ComputerUseEvent::PermissionStatus {
                        permission,
                        granted: self.platform.check_permission(permission),
                    }
                }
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
            transition =
                ComputerUseMachine::transition(&transition.state, event, &transition.context);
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
    fn approved_device_input_checks_permission_then_executes() {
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
        let context = ComputerUseContext::default();
        let checking =
            ComputerUseMachine::start(ComputerUseEvent::ActionRequested(request.clone()), &context);
        assert!(matches!(
            checking.state,
            ComputerUseState::CheckingPermission {
                permission: ComputerUsePermission::Accessibility,
                ..
            }
        ));
        assert_eq!(
            checking.effects,
            vec![ComputerUseEffect::CheckPermission {
                permission: ComputerUsePermission::Accessibility,
            }]
        );

        let performing = ComputerUseMachine::transition(
            &checking.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: true,
            },
            &checking.context,
        );
        assert!(matches!(
            performing.state,
            ComputerUseState::Performing { .. }
        ));
        assert_eq!(
            performing.effects,
            vec![ComputerUseEffect::Perform(request.clone())]
        );

        let performed = ComputerUseMachine::transition(
            &performing.state,
            ComputerUseEvent::ActionCompleted,
            &performing.context,
        );
        assert_eq!(
            performed.effects,
            vec![ComputerUseEffect::Observe(request.observation_request())]
        );
    }

    #[test]
    fn permission_prompt_is_contextual_and_only_shown_once() {
        let context = ComputerUseContext::default();
        let request = ComputerUseObserveRequest {
            target_process_name: None,
            include_screenshot: true,
        };
        let checking =
            ComputerUseMachine::start(ComputerUseEvent::ObservationRequested(request), &context);
        assert_eq!(
            checking.effects,
            vec![ComputerUseEffect::CheckPermission {
                permission: ComputerUsePermission::Accessibility,
            }]
        );

        let rationale = ComputerUseMachine::transition(
            &checking.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: false,
            },
            &checking.context,
        );
        assert!(matches!(
            rationale.state,
            ComputerUseState::AwaitingPermissionRationale {
                permission: ComputerUsePermission::Accessibility,
                ..
            }
        ));
        assert_eq!(
            rationale.effects,
            vec![ComputerUseEffect::ShowPermissionRationale {
                permission: ComputerUsePermission::Accessibility,
                title: "Agent Please needs Accessibility access".to_string(),
                message: "To read the interface and click or type in the app you're working in, allow Agent Please in System Settings → Privacy & Security → Accessibility. macOS will ask you to confirm next.".to_string(),
            }]
        );
        assert_eq!(
            rationale.context.prompted_permissions,
            vec![ComputerUsePermission::Accessibility]
        );

        let requesting = ComputerUseMachine::transition(
            &rationale.state,
            ComputerUseEvent::PermissionRationaleAccepted,
            &rationale.context,
        );
        assert!(matches!(
            requesting.state,
            ComputerUseState::AwaitingSystemPermission {
                permission: ComputerUsePermission::Accessibility,
                ..
            }
        ));
        assert_eq!(
            requesting.effects,
            vec![ComputerUseEffect::RequestSystemPermission {
                permission: ComputerUsePermission::Accessibility,
            }]
        );

        let screen_recording = ComputerUseMachine::transition(
            &requesting.state,
            ComputerUseEvent::SystemPermissionResolved {
                permission: ComputerUsePermission::Accessibility,
                granted: true,
            },
            &requesting.context,
        );
        assert!(matches!(
            screen_recording.state,
            ComputerUseState::CheckingPermission {
                permission: ComputerUsePermission::ScreenRecording,
                ..
            }
        ));
        assert_eq!(
            screen_recording.effects,
            vec![ComputerUseEffect::CheckPermission {
                permission: ComputerUsePermission::ScreenRecording,
            }]
        );

        let repeated = ComputerUseMachine::start(
            ComputerUseEvent::ObservationRequested(ComputerUseObserveRequest {
                target_process_name: None,
                include_screenshot: true,
            }),
            &rationale.context,
        );
        let denied = ComputerUseMachine::transition(
            &repeated.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: false,
            },
            &repeated.context,
        );
        assert!(matches!(denied.state, ComputerUseState::Failed { .. }));
        assert!(denied.effects.is_empty());
    }

    #[test]
    fn permission_wait_is_machine_driven() {
        let context = ComputerUseContext::default();
        let request = ComputerUseObserveRequest {
            target_process_name: None,
            include_screenshot: false,
        };
        let checking =
            ComputerUseMachine::start(ComputerUseEvent::ObservationRequested(request), &context);
        let rationale = ComputerUseMachine::transition(
            &checking.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: false,
            },
            &checking.context,
        );
        let awaiting = ComputerUseMachine::transition(
            &rationale.state,
            ComputerUseEvent::PermissionRationaleAccepted,
            &rationale.context,
        );
        let waiting = ComputerUseMachine::transition(
            &awaiting.state,
            ComputerUseEvent::SystemPermissionResolved {
                permission: ComputerUsePermission::Accessibility,
                granted: false,
            },
            &awaiting.context,
        );
        assert!(matches!(
            waiting.state,
            ComputerUseState::AwaitingPermissionGrant {
                poll_attempts_remaining: PERMISSION_POLL_ATTEMPTS,
                ..
            }
        ));
        assert_eq!(
            waiting.effects,
            vec![ComputerUseEffect::WaitForPermission {
                permission: ComputerUsePermission::Accessibility,
                delay_milliseconds: PERMISSION_POLL_INTERVAL_MILLISECONDS,
            }]
        );

        let retry = ComputerUseMachine::transition(
            &waiting.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: false,
            },
            &waiting.context,
        );
        assert!(matches!(
            retry.state,
            ComputerUseState::AwaitingPermissionGrant {
                poll_attempts_remaining,
                ..
            } if poll_attempts_remaining == PERMISSION_POLL_ATTEMPTS - 1
        ));
        assert_eq!(
            retry.effects,
            vec![ComputerUseEffect::WaitForPermission {
                permission: ComputerUsePermission::Accessibility,
                delay_milliseconds: PERMISSION_POLL_INTERVAL_MILLISECONDS,
            }]
        );

        let granted = ComputerUseMachine::transition(
            &retry.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: true,
            },
            &retry.context,
        );
        assert!(matches!(granted.state, ComputerUseState::Observing { .. }));
        assert!(matches!(
            granted.effects.as_slice(),
            [ComputerUseEffect::Observe(_)]
        ));

        let final_attempt = ComputerUseState::AwaitingPermissionGrant {
            request: ComputerUseRequest::Observe(ComputerUseObserveRequest {
                target_process_name: None,
                include_screenshot: false,
            }),
            permission: ComputerUsePermission::Accessibility,
            remaining_permissions: Vec::new(),
            poll_attempts_remaining: 1,
        };
        let failed = ComputerUseMachine::transition(
            &final_attempt,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: false,
            },
            &retry.context,
        );
        assert!(matches!(failed.state, ComputerUseState::Failed { .. }));
        assert!(failed.effects.is_empty());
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
    fn observation_target_mismatch_is_rejected_by_the_machine() {
        let context = ComputerUseContext::default();
        let checking = ComputerUseMachine::start(
            ComputerUseEvent::ObservationRequested(ComputerUseObserveRequest {
                target_process_name: Some("TextEdit".to_string()),
                include_screenshot: false,
            }),
            &context,
        );
        let observing = ComputerUseMachine::transition(
            &checking.state,
            ComputerUseEvent::PermissionStatus {
                permission: ComputerUsePermission::Accessibility,
                granted: true,
            },
            &checking.context,
        );
        let result = ComputerUseMachine::transition(
            &observing.state,
            ComputerUseEvent::ObservationReceived(ComputerUseObservation {
                app: ComputerUseApp {
                    process_id: 42,
                    name: "Safari".to_string(),
                },
                window_title: None,
                focused_element_id: None,
                elements: Vec::new(),
                screenshot_jpeg: None,
                screenshot_size: None,
            }),
            &observing.context,
        );
        assert!(
            matches!(result.state, ComputerUseState::Failed { message } if message == "TextEdit is not the active application.")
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
