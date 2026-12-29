use std::collections::{BTreeMap, HashMap, VecDeque};
use std::sync::Arc;

use serde_json::{Value, json};

use crate::models::{
    DecisionRequestPayload, DecisionRequestPayloadQuestionsValue, DecisionRequestedRequest,
    UserTransitionRequest, UserTransitionResponse, decision_request_payload_questions_value,
    decision_requested_request,
};
use crate::shared::transport::perform_user_transition;

pub type Inputs = BTreeMap<String, String>;
pub type ConfirmAction = Arc<dyn Fn(Risk, String) -> bool + Send + Sync>;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AppIdentity {
    pub process_id: u32,
    pub name: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Element {
    pub id: String,
    pub role: String,
    pub title: Option<String>,
    pub value: Option<String>,
    pub frame: Option<Rect>,
    pub actions: Vec<String>,
    pub is_secure: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Observation {
    pub app: AppIdentity,
    pub window_title: Option<String>,
    pub focused_element_id: Option<String>,
    pub elements: Vec<Element>,
    pub screenshot_jpeg: Option<Vec<u8>>,
    pub screenshot_size: Option<(u32, u32)>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    Press { element_id: String },
    SetValue { element_id: String, value: String },
    TypeText(String),
    Key { key: String, modifiers: Vec<String> },
    Scroll { direction: String, amount: i32 },
    ClickPoint { x: f64, y: f64 },
    OpenApplication { application_id: String },
    OpenUrl { url: String },
    Finish(String),
    NeedsInput(String),
    Escalate(String),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Decision {
    Act(Action),
    Done(String),
    NeedsInput(String),
    Escalate(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Risk {
    Send,
    Delete,
    Purchase,
    Credentials,
    PermissionChange,
    Install,
}

impl Risk {
    pub fn label(&self) -> &'static str {
        match self {
            Self::Send => "send",
            Self::Delete => "delete",
            Self::Purchase => "purchase",
            Self::Credentials => "credentials",
            Self::PermissionChange => "permission change",
            Self::Install => "install",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Request {
    pub id: String,
    pub goal: String,
    pub inputs: Inputs,
    pub allowed_risks: Vec<Risk>,
    pub allowed_process_names: Vec<String>,
    pub target_process_name: Option<String>,
    pub include_screenshot: bool,
    pub prefer_vision: bool,
    pub max_steps: usize,
}

impl Request {
    pub fn new(goal: impl Into<String>) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            goal: goal.into(),
            inputs: Inputs::new(),
            allowed_risks: Vec::new(),
            allowed_process_names: Vec::new(),
            target_process_name: None,
            include_screenshot: false,
            prefer_vision: false,
            max_steps: 30,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct PendingAction {
    pub action: Action,
    pub risk: Risk,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Run {
    pub request: Request,
    pub observation: Option<Observation>,
    pub approved_process_names: Vec<String>,
    pub step: usize,
    pub last_action: Option<Action>,
    pub vision_requested_step: Option<usize>,
}

impl Run {
    fn new(request: Request) -> Self {
        Self {
            approved_process_names: request.allowed_process_names.clone(),
            request,
            observation: None,
            step: 0,
            last_action: None,
            vision_requested_step: None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum State {
    Idle,
    Running(Run),
    Acting(Run),
    Verifying(Run),
    RequestingAppPermission(Run, AppIdentity),
    Confirming(Run, PendingAction),
    NeedsInput(String),
    Escalated(String),
    Completed(String),
    Failed(String),
    Stopped,
}

impl State {
    pub fn active_run_id(&self) -> Option<&str> {
        match self {
            Self::Running(run)
            | Self::Acting(run)
            | Self::Verifying(run)
            | Self::RequestingAppPermission(run, _)
            | Self::Confirming(run, _) => Some(&run.request.id),
            _ => None,
        }
    }

    pub fn active_run(&self) -> Option<&Run> {
        match self {
            Self::Running(run)
            | Self::Acting(run)
            | Self::Verifying(run)
            | Self::RequestingAppPermission(run, _)
            | Self::Confirming(run, _) => Some(run),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    Start(Request),
    ObservationCaptured {
        run_id: String,
        result: Result<Observation, String>,
    },
    DecisionMade {
        run_id: String,
        result: Result<Decision, String>,
    },
    ActionPerformed {
        run_id: String,
        result: Result<(), String>,
    },
    ActionVerified {
        run_id: String,
        result: Result<Observation, String>,
    },
    ConfirmationResolved {
        run_id: String,
        approved: bool,
    },
    AppPermissionResolved {
        run_id: String,
        granted: bool,
    },
    StopRequested,
    UserIntervened {
        run_id: String,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub enum Effect {
    Observe {
        run_id: String,
        target_process_name: Option<String>,
        include_screenshot: bool,
    },
    Decide {
        run_id: String,
        request: Box<Request>,
        observation: Box<Observation>,
        step: usize,
        last_action: Option<Action>,
    },
    Perform {
        run_id: String,
        action: Action,
    },
    Verify {
        run_id: String,
        action: Action,
        target_process_name: Option<String>,
        include_screenshot: bool,
    },
    RequestAppPermission {
        run_id: String,
        app: AppIdentity,
    },
    StartMonitoring {
        run_id: String,
    },
    StopMonitoring {
        run_id: String,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub type DecideActor =
    dyn Fn(Request, Observation, usize, Option<Action>) -> Result<Decision, String> + Send + Sync;
pub type SettleAndObserveActor =
    dyn Fn(Action, Option<String>, bool) -> Result<Observation, String> + Send + Sync;

pub struct Actors {
    pub observe: Arc<dyn Fn(Option<String>, bool) -> Result<Observation, String> + Send + Sync>,
    pub decide: Arc<DecideActor>,
    pub perform: Arc<dyn Fn(Action) -> Result<(), String> + Send + Sync>,
    pub settle_and_observe: Arc<SettleAndObserveActor>,
    pub request_app_permission: Arc<dyn Fn(AppIdentity) -> bool + Send + Sync>,
    pub last_input_tick: Arc<dyn Fn() -> u32 + Send + Sync>,
}

pub fn instant_decision(
    request: &Request,
    step: usize,
    observation: Option<&Observation>,
) -> Option<Decision> {
    let goal = request.goal.trim();
    let lowercased = goal.to_lowercase();
    let action = match lowercased.as_str() {
        "scroll down" => Action::Scroll {
            direction: "down".to_string(),
            amount: 3,
        },
        "scroll up" => Action::Scroll {
            direction: "up".to_string(),
            amount: 3,
        },
        "open edge" | "open microsoft edge" => Action::OpenApplication {
            application_id: "msedge".to_string(),
        },
        "open chrome" | "open google chrome" => Action::OpenApplication {
            application_id: "chrome".to_string(),
        },
        "open notepad" => Action::OpenApplication {
            application_id: "notepad".to_string(),
        },
        "open explorer" | "open file explorer" => Action::OpenApplication {
            application_id: "explorer".to_string(),
        },
        _ => {
            let query = lowercased.strip_prefix("search for ")?;
            let encoded =
                url::form_urlencoded::byte_serialize(query.as_bytes()).collect::<String>();
            Action::OpenUrl {
                url: format!("https://www.google.com/search?q={encoded}"),
            }
        }
    };
    if step > 0 {
        if let Action::OpenApplication { application_id } = &action {
            let matches = match application_id.as_str() {
                "msedge" => observation
                    .map(|observation| observation.app.name.to_lowercase().contains("edge"))
                    .unwrap_or(true),
                "chrome" => observation
                    .map(|observation| observation.app.name.to_lowercase().contains("chrome"))
                    .unwrap_or(true),
                "notepad" => observation
                    .map(|observation| observation.app.name.to_lowercase().contains("notepad"))
                    .unwrap_or(true),
                "explorer" => observation
                    .map(|observation| {
                        let name = observation.app.name.to_lowercase();
                        name.contains("explorer") || name.contains("file")
                    })
                    .unwrap_or(true),
                _ => true,
            };
            if matches {
                return Some(Decision::Done(format!("Completed {goal}")));
            }
            if step >= 3 {
                return Some(Decision::Escalate(format!(
                    "{} did not become active.",
                    application_id
                )));
            }
            return Some(Decision::Act(action));
        }
        return Some(Decision::Done(format!("Completed {goal}")));
    }
    Some(Decision::Act(action))
}

pub fn risk_for(action: &Action, observation: Option<&Observation>) -> Option<Risk> {
    let element = match action {
        Action::Press { element_id } | Action::SetValue { element_id, .. } => {
            observation.and_then(|observation| {
                observation
                    .elements
                    .iter()
                    .find(|element| &element.id == element_id)
            })
        }
        Action::ClickPoint { x, y } => observation.and_then(|observation| {
            observation.elements.iter().find(|element| {
                element.frame.is_some_and(|frame| {
                    *x >= frame.x
                        && *x <= frame.x + frame.width
                        && *y >= frame.y
                        && *y <= frame.y + frame.height
                })
            })
        }),
        _ => None,
    };
    let text = [
        element.and_then(|element| element.title.as_deref()),
        element.and_then(|element| element.value.as_deref()),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>()
    .join(" ")
    .to_lowercase();
    if ["send", "submit", "post", "publish", "share"]
        .iter()
        .any(|word| text.contains(word))
    {
        return Some(Risk::Send);
    }
    if ["delete", "remove", "trash"]
        .iter()
        .any(|word| text.contains(word))
    {
        return Some(Risk::Delete);
    }
    if ["buy", "purchase", "pay", "checkout", "subscribe"]
        .iter()
        .any(|word| text.contains(word))
    {
        return Some(Risk::Purchase);
    }
    if element.is_some_and(|element| element.is_secure) {
        return Some(Risk::Credentials);
    }
    if matches!(action, Action::TypeText(_))
        && observation.is_some_and(|observation| {
            observation
                .focused_element_id
                .as_ref()
                .and_then(|focused| {
                    observation
                        .elements
                        .iter()
                        .find(|element| &element.id == focused)
                })
                .is_some_and(|element| element.is_secure)
        })
    {
        return Some(Risk::Credentials);
    }
    None
}

fn needs_vision_fallback(run: &Run, observation: &Observation) -> bool {
    if observation.screenshot_jpeg.is_some() || run.vision_requested_step == Some(run.step) {
        return false;
    }
    !observation.elements.iter().any(|element| {
        element.actions.iter().any(|action| action == "Invoke")
            || element.role.contains("button")
            || element.role.contains("edit")
            || element.role.contains("text")
            || element.role == "hyperlink"
    })
}

fn stop_effect(run_id: &str) -> Vec<Effect> {
    vec![Effect::StopMonitoring {
        run_id: run_id.to_string(),
    }]
}

pub fn transition(state: &State, event: &Event) -> Transition {
    use Event::*;
    use State::*;

    match (state, event) {
        (
            Idle | Completed(_) | Failed(_) | Stopped | NeedsInput(_) | Escalated(_),
            Start(request),
        ) => {
            let run = Run::new(request.clone());
            Transition {
                state: Running(run),
                effects: vec![
                    Effect::StartMonitoring {
                        run_id: request.id.clone(),
                    },
                    Effect::Observe {
                        run_id: request.id.clone(),
                        target_process_name: request.target_process_name.clone(),
                        include_screenshot: request.include_screenshot,
                    },
                ],
            }
        }
        (Running(run), ObservationCaptured { run_id, result }) if run_id == &run.request.id => {
            match result {
                Ok(observation) => {
                    let mut run = run.clone();
                    if !run
                        .approved_process_names
                        .iter()
                        .any(|name| name == &observation.app.name)
                    {
                        run.observation = Some(observation.clone());
                        return Transition {
                            state: RequestingAppPermission(run, observation.app.clone()),
                            effects: vec![Effect::RequestAppPermission {
                                run_id: run_id.clone(),
                                app: observation.app.clone(),
                            }],
                        };
                    }
                    if needs_vision_fallback(&run, observation) {
                        run.vision_requested_step = Some(run.step);
                        run.observation = Some(observation.clone());
                        return Transition {
                            state: Running(run),
                            effects: vec![Effect::Observe {
                                run_id: run_id.clone(),
                                target_process_name: None,
                                include_screenshot: true,
                            }],
                        };
                    }
                    run.observation = Some(observation.clone());
                    Transition {
                        state: Running(run.clone()),
                        effects: vec![Effect::Decide {
                            run_id: run_id.clone(),
                            request: Box::new(run.request),
                            observation: Box::new(observation.clone()),
                            step: run.step,
                            last_action: run.last_action,
                        }],
                    }
                }
                Err(message) => Transition {
                    state: Failed(message.clone()),
                    effects: stop_effect(run_id),
                },
            }
        }
        (RequestingAppPermission(run, app), AppPermissionResolved { run_id, granted })
            if run_id == &run.request.id =>
        {
            if !granted {
                return Transition {
                    state: Failed(format!("Permission to control {} was declined.", app.name)),
                    effects: stop_effect(run_id),
                };
            }
            let mut run = run.clone();
            if !run
                .approved_process_names
                .iter()
                .any(|name| name == &app.name)
            {
                run.approved_process_names.push(app.name.clone());
            }
            let Some(observation) = run.observation.clone() else {
                return Transition {
                    state: Running(run.clone()),
                    effects: vec![Effect::Observe {
                        run_id: run_id.clone(),
                        target_process_name: run.request.target_process_name.clone(),
                        include_screenshot: run.request.include_screenshot,
                    }],
                };
            };
            if needs_vision_fallback(&run, &observation) {
                let mut run = run.clone();
                run.vision_requested_step = Some(run.step);
                return Transition {
                    state: Running(run.clone()),
                    effects: vec![Effect::Observe {
                        run_id: run_id.clone(),
                        target_process_name: run.request.target_process_name.clone(),
                        include_screenshot: true,
                    }],
                };
            }
            Transition {
                state: Running(run.clone()),
                effects: vec![Effect::Decide {
                    run_id: run_id.clone(),
                    request: Box::new(run.request),
                    observation: Box::new(observation),
                    step: run.step,
                    last_action: run.last_action,
                }],
            }
        }
        (Running(run), DecisionMade { run_id, result }) if run_id == &run.request.id => {
            match result {
                Ok(Decision::Done(message)) => Transition {
                    state: Completed(message.clone()),
                    effects: stop_effect(run_id),
                },
                Ok(Decision::NeedsInput(question)) => Transition {
                    state: NeedsInput(question.clone()),
                    effects: stop_effect(run_id),
                },
                Ok(Decision::Escalate(reason)) => Transition {
                    state: Escalated(reason.clone()),
                    effects: stop_effect(run_id),
                },
                Ok(Decision::Act(action)) => {
                    let risk = risk_for(action, run.observation.as_ref());
                    if let Some(risk) = risk
                        && !run.request.allowed_risks.contains(&risk)
                    {
                        return Transition {
                            state: Confirming(
                                run.clone(),
                                PendingAction {
                                    action: action.clone(),
                                    risk,
                                },
                            ),
                            effects: Vec::new(),
                        };
                    }
                    let mut run = run.clone();
                    run.last_action = Some(action.clone());
                    Transition {
                        state: Acting(run),
                        effects: vec![Effect::Perform {
                            run_id: run_id.clone(),
                            action: action.clone(),
                        }],
                    }
                }
                Err(message) => Transition {
                    state: Failed(message.clone()),
                    effects: stop_effect(run_id),
                },
            }
        }
        (Confirming(run, pending), ConfirmationResolved { run_id, approved })
            if run_id == &run.request.id =>
        {
            if !approved {
                return Transition {
                    state: Failed(format!(
                        "The {} action was not approved.",
                        pending.risk.label()
                    )),
                    effects: stop_effect(run_id),
                };
            }
            let mut run = run.clone();
            run.last_action = Some(pending.action.clone());
            Transition {
                state: Acting(run),
                effects: vec![Effect::Perform {
                    run_id: run_id.clone(),
                    action: pending.action.clone(),
                }],
            }
        }
        (Acting(run), ActionPerformed { run_id, result }) if run_id == &run.request.id => {
            match result {
                Ok(()) => {
                    let mut run = run.clone();
                    run.step += 1;
                    run.observation = None;
                    if run.step >= run.request.max_steps {
                        return Transition {
                            state: Failed("The computer-use step limit was reached.".to_string()),
                            effects: stop_effect(run_id),
                        };
                    }
                    let Some(last_action) = run.last_action.clone() else {
                        return Transition {
                            state: Failed("The completed action is unknown.".to_string()),
                            effects: stop_effect(run_id),
                        };
                    };
                    Transition {
                        state: Verifying(run.clone()),
                        effects: vec![Effect::Verify {
                            run_id: run_id.clone(),
                            action: last_action,
                            target_process_name: run.request.target_process_name.clone(),
                            include_screenshot: run.request.include_screenshot,
                        }],
                    }
                }
                Err(message) => Transition {
                    state: Failed(message.clone()),
                    effects: stop_effect(run_id),
                },
            }
        }
        (Verifying(run), ActionVerified { run_id, result }) if run_id == &run.request.id => {
            match result {
                Ok(observation) => {
                    let mut run = run.clone();
                    run.observation = Some(observation.clone());
                    Transition {
                        state: Running(run.clone()),
                        effects: vec![Effect::Decide {
                            run_id: run_id.clone(),
                            request: Box::new(run.request),
                            observation: Box::new(observation.clone()),
                            step: run.step,
                            last_action: run.last_action,
                        }],
                    }
                }
                Err(message) => Transition {
                    state: Failed(message.clone()),
                    effects: stop_effect(run_id),
                },
            }
        }
        (
            Idle
            | Running(_)
            | Acting(_)
            | Verifying(_)
            | RequestingAppPermission(_, _)
            | Confirming(_, _)
            | NeedsInput(_)
            | Escalated(_),
            StopRequested,
        ) => Transition {
            state: Stopped,
            effects: state.active_run_id().map(stop_effect).unwrap_or_default(),
        },
        (
            Running(run)
            | Acting(run)
            | Verifying(run)
            | RequestingAppPermission(run, _)
            | Confirming(run, _),
            UserIntervened { run_id },
        ) if run_id == &run.request.id => Transition {
            state: Stopped,
            effects: stop_effect(run_id),
        },
        _ => Transition {
            state: state.clone(),
            effects: Vec::new(),
        },
    }
}

fn terminal_result(state: &State) -> Option<Result<String, String>> {
    match state {
        State::Completed(message) => Some(Ok(message.clone())),
        State::Failed(message) | State::NeedsInput(message) | State::Escalated(message) => {
            Some(Err(message.clone()))
        }
        State::Stopped => Some(Err("Computer use was stopped.".to_string())),
        _ => None,
    }
}

pub fn run(request: Request, actors: &Actors, confirm: ConfirmAction) -> Result<String, String> {
    let mut state = State::Idle;
    let mut events = VecDeque::from([Event::Start(request)]);
    let mut last_input_tick = (actors.last_input_tick)();

    while let Some(event) = events.pop_front() {
        let transition = transition(&state, &event);
        state = transition.state;
        for effect in transition.effects {
            match effect {
                Effect::Observe {
                    run_id,
                    target_process_name,
                    include_screenshot,
                } => {
                    let result = (actors.observe)(target_process_name, include_screenshot);
                    events.push_back(Event::ObservationCaptured { run_id, result });
                }
                Effect::Decide {
                    run_id,
                    request,
                    observation,
                    step,
                    last_action,
                } => {
                    if (actors.last_input_tick)() != last_input_tick {
                        state = State::Stopped;
                        break;
                    }
                    let result = (actors.decide)(*request, *observation, step, last_action);
                    events.push_back(Event::DecisionMade { run_id, result });
                }
                Effect::Perform { run_id, action } => {
                    if (actors.last_input_tick)() != last_input_tick {
                        state = State::Stopped;
                        break;
                    }
                    let result = (actors.perform)(action);
                    last_input_tick = (actors.last_input_tick)();
                    events.push_back(Event::ActionPerformed { run_id, result });
                }
                Effect::Verify {
                    run_id,
                    action,
                    target_process_name,
                    include_screenshot,
                } => {
                    let result = (actors.settle_and_observe)(
                        action,
                        target_process_name,
                        include_screenshot,
                    );
                    events.push_back(Event::ActionVerified { run_id, result });
                }
                Effect::RequestAppPermission { run_id, app } => {
                    let granted = (actors.request_app_permission)(app);
                    last_input_tick = (actors.last_input_tick)();
                    events.push_back(Event::AppPermissionResolved { run_id, granted });
                }
                Effect::StartMonitoring { .. } => {
                    last_input_tick = (actors.last_input_tick)();
                }
                Effect::StopMonitoring { .. } => {}
            }
        }
        if let Some(result) = terminal_result(&state) {
            return result;
        }
        if let State::Confirming(run, pending) = &state {
            let approved = confirm(pending.risk.clone(), run.request.goal.clone());
            last_input_tick = (actors.last_input_tick)();
            events.push_back(Event::ConfirmationResolved {
                run_id: run.request.id.clone(),
                approved,
            });
        }
    }
    terminal_result(&state).unwrap_or_else(|| Err("Computer use ended unexpectedly.".to_string()))
}

pub fn decision_criteria(
    observation: &Observation,
    input_keys: &[String],
) -> BTreeMap<String, String> {
    let mut criteria = BTreeMap::from([
        ("scroll:down".to_string(), "Scroll down".to_string()),
        ("scroll:up".to_string(), "Scroll up".to_string()),
        ("done".to_string(), "The goal is complete".to_string()),
        (
            "escalate".to_string(),
            "The screen is ambiguous or needs help".to_string(),
        ),
    ]);
    for key in input_keys {
        criteria.insert(format!("type:{key}"), format!("Type the {key} input"));
    }
    for element in observation.elements.iter().take(80) {
        let label = element
            .title
            .as_deref()
            .or(element.value.as_deref())
            .unwrap_or(&element.role);
        if element.actions.iter().any(|action| action == "Invoke") {
            criteria.insert(format!("press:{}", element.id), format!("Press {label}"));
        }
        if element.actions.iter().any(|action| action == "SetValue") {
            for key in input_keys {
                criteria.insert(
                    format!("set:{}:{key}", element.id),
                    format!("Set {label} to the {key} input"),
                );
            }
        }
    }
    criteria
}

pub fn decision_for_choice(choice: &str, request: &Request, observation: &Observation) -> Decision {
    match choice {
        "done" => return Decision::Done(format!("Completed {}", request.goal)),
        "scroll:down" => {
            return Decision::Act(Action::Scroll {
                direction: "down".to_string(),
                amount: 3,
            });
        }
        "scroll:up" => {
            return Decision::Act(Action::Scroll {
                direction: "up".to_string(),
                amount: 3,
            });
        }
        "escalate" => {
            return Decision::Escalate(
                "The decision model needs help with this screen.".to_string(),
            );
        }
        _ => {}
    }
    if let Some(element_id) = choice.strip_prefix("press:") {
        return Decision::Act(Action::Press {
            element_id: element_id.to_string(),
        });
    }
    if let Some(input_key) = choice.strip_prefix("type:") {
        return match request.inputs.get(input_key) {
            Some(value) => Decision::Act(Action::TypeText(value.clone())),
            None => Decision::Escalate(format!("The decision model needs the {input_key} input.")),
        };
    }
    if let Some(rest) = choice.strip_prefix("set:") {
        let mut parts = rest.splitn(2, ':');
        let element_id = parts.next().unwrap_or_default();
        let input_key = parts.next().unwrap_or_default();
        return match request.inputs.get(input_key) {
            Some(value) => Decision::Act(Action::SetValue {
                element_id: element_id.to_string(),
                value: value.clone(),
            }),
            None => Decision::Escalate(format!("The decision model needs the {input_key} input.")),
        };
    }
    if let Some(coordinates) = choice.strip_prefix("click:") {
        let mut parts = coordinates.split(',');
        let x = parts.next().and_then(|value| value.parse::<f64>().ok());
        let y = parts.next().and_then(|value| value.parse::<f64>().ok());
        if let (Some(x), Some(y)) = (x, y)
            && (0.0..=1000.0).contains(&x)
            && (0.0..=1000.0).contains(&y)
        {
            let (width, height) = observation.screenshot_size.unwrap_or((1440, 900));
            return Decision::Act(Action::ClickPoint {
                x: x / 1000.0 * width as f64,
                y: y / 1000.0 * height as f64,
            });
        }
    }
    let _ = observation;
    Decision::Escalate("The decision model returned an unknown action.".to_string())
}

pub fn decide(
    api_base_url: &str,
    request: &Request,
    observation: &Observation,
    step: usize,
    last_action: Option<Action>,
) -> Result<Decision, String> {
    decide_with_vision(api_base_url, None, request, observation, step, last_action)
}

pub fn decide_with_vision(
    api_base_url: &str,
    vision: Option<&super::vision::VisionClient>,
    request: &Request,
    observation: &Observation,
    step: usize,
    last_action: Option<Action>,
) -> Result<Decision, String> {
    if let Some(decision) = instant_decision(request, step, Some(observation)) {
        return Ok(decision);
    }
    let input_keys = request.inputs.keys().cloned().collect::<Vec<_>>();
    let criteria = decision_criteria(observation, &input_keys);
    let has_accessibility_actions = criteria
        .keys()
        .any(|choice| choice.starts_with("press:") || choice.starts_with("set:"));
    if let Some(vision) = vision
        && observation.screenshot_jpeg.is_some()
        && (request.prefer_vision || !has_accessibility_actions)
        && !observation.elements.iter().any(|element| element.is_secure)
        && let Ok(decision) = vision.decide(request, observation, step, last_action.clone())
    {
        return Ok(decision);
    }
    let criteria = decision_criteria(observation, &input_keys);
    let criteria = serde_json::to_value(criteria)
        .map_err(|error| format!("Couldn't encode decision criteria: {error}"))?;
    let question = DecisionRequestPayloadQuestionsValue {
        r#type: decision_request_payload_questions_value::Type::Choice,
        instructions: Some("Choose the next action for the user's goal.".to_string()),
        criteria: Some(Some(criteria)),
    };
    let elements = observation
        .elements
        .iter()
        .take(80)
        .map(|element| {
            json!({
                "id": element.id,
                "role": element.role,
                "title": element.title,
                "value": element.value,
                "isSecure": element.is_secure,
            })
        })
        .collect::<Vec<_>>();
    let state = json!({
        "goal": request.goal,
        "app": observation.app.name,
        "windowTitle": observation.window_title.clone().unwrap_or_default(),
        "elements": elements,
        "inputKeys": input_keys,
        "step": step,
        "lastAction": last_action
            .map(|action| format!("{action:?}"))
            .unwrap_or_else(|| "none".to_string()),
        "focusedElementID": observation.focused_element_id,
    });
    let mut questions = HashMap::new();
    questions.insert("next".to_string(), question);
    let transition = UserTransitionRequest::DecisionRequested(Box::new(DecisionRequestedRequest {
        r#type: decision_requested_request::Type::DecisionRequested,
        payload: Box::new(DecisionRequestPayload {
            state: Some(state),
            questions,
        }),
    }));
    match perform_user_transition(api_base_url, &transition)? {
        UserTransitionResponse::DecisionCreated(response) => {
            let choice = response
                .payload
                .answers
                .get("next")
                .and_then(|answer| answer.get("choice"))
                .and_then(Value::as_str)
                .ok_or_else(|| "The decision service returned an invalid answer.".to_string())?;
            Ok(decision_for_choice(choice, request, observation))
        }
        UserTransitionResponse::DecisionFailed(response) => Err(response.payload.error.message),
        _ => Err("The Agent Please service returned an unexpected decision response.".to_string()),
    }
}

#[cfg(test)]
#[path = "computer_use_machine.test.rs"]
mod tests;
