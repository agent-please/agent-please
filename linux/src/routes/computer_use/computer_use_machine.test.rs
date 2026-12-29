use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

use super::*;

fn request() -> Request {
    Request {
        id: "run-1".to_string(),
        goal: "Save the document".to_string(),
        inputs: Inputs::from([("query".to_string(), "swift".to_string())]),
        allowed_risks: Vec::new(),
        allowed_process_names: vec!["Editor".to_string()],
        target_process_name: None,
        include_screenshot: false,
        prefer_vision: false,
        max_steps: 30,
    }
}

fn app() -> AppIdentity {
    AppIdentity {
        process_id: 42,
        name: "Editor".to_string(),
    }
}

fn element(id: &str, title: &str) -> Element {
    Element {
        id: id.to_string(),
        role: "button".to_string(),
        title: Some(title.to_string()),
        value: None,
        frame: Some(Rect {
            x: 10.0,
            y: 10.0,
            width: 100.0,
            height: 40.0,
        }),
        actions: vec!["Invoke".to_string()],
        is_secure: false,
    }
}

fn observation(elements: Vec<Element>) -> Observation {
    Observation {
        app: app(),
        window_title: Some("Document".to_string()),
        focused_element_id: None,
        elements,
        screenshot_jpeg: None,
        screenshot_size: None,
    }
}

fn actors(decisions: Vec<Decision>, actions: Arc<Mutex<Vec<Action>>>) -> Actors {
    let decisions = Arc::new(Mutex::new(VecDeque::from(decisions)));
    Actors {
        observe: Arc::new(|_, _| Ok(observation(vec![element("0.1", "Save")]))),
        decide: Arc::new(move |_, _, _, _| {
            Ok(decisions
                .lock()
                .expect("decision lock")
                .pop_front()
                .unwrap_or(Decision::Done("Finished".to_string())))
        }),
        perform: Arc::new(move |action| {
            actions.lock().expect("action lock").push(action);
            Ok(())
        }),
        settle_and_observe: Arc::new(|_, _, _| Ok(observation(vec![element("0.1", "Saved")]))),
        request_app_permission: Arc::new(|_| true),
        last_input_tick: Arc::new(|| 0),
    }
}

#[test]
fn start_observes_and_monitors() {
    let transition = transition(&State::Idle, &Event::Start(request()));
    assert!(matches!(transition.state, State::Running(_)));
    assert_eq!(
        transition.effects,
        vec![
            Effect::StartMonitoring {
                run_id: "run-1".to_string()
            },
            Effect::Observe {
                run_id: "run-1".to_string(),
                target_process_name: None,
                include_screenshot: false,
            },
        ]
    );
}

#[test]
fn unknown_application_requests_permission() {
    let mut request = request();
    request.allowed_process_names.clear();
    let started = transition(&State::Idle, &Event::Start(request));
    let observed = transition(
        &started.state,
        &Event::ObservationCaptured {
            run_id: "run-1".to_string(),
            result: Ok(observation(vec![element("0.1", "Save")])),
        },
    );
    assert!(matches!(
        observed.state,
        State::RequestingAppPermission(_, _)
    ));
    assert_eq!(
        observed.effects,
        vec![Effect::RequestAppPermission {
            run_id: "run-1".to_string(),
            app: app(),
        }]
    );
}

#[test]
fn consequential_actions_require_confirmation() {
    let started = transition(&State::Idle, &Event::Start(request()));
    let observed = transition(
        &started.state,
        &Event::ObservationCaptured {
            run_id: "run-1".to_string(),
            result: Ok(observation(vec![element("0.1", "Send")])),
        },
    );
    let decided = transition(
        &observed.state,
        &Event::DecisionMade {
            run_id: "run-1".to_string(),
            result: Ok(Decision::Act(Action::Press {
                element_id: "0.1".to_string(),
            })),
        },
    );
    assert!(matches!(
        decided.state,
        State::Confirming(
            _,
            PendingAction {
                risk: Risk::Send,
                ..
            }
        )
    ));

    let denied = transition(
        &decided.state,
        &Event::ConfirmationResolved {
            run_id: "run-1".to_string(),
            approved: false,
        },
    );
    assert!(matches!(denied.state, State::Failed(_)));
}

#[test]
fn actions_are_verified_before_the_next_decision() {
    let started = transition(&State::Idle, &Event::Start(request()));
    let observed = transition(
        &started.state,
        &Event::ObservationCaptured {
            run_id: "run-1".to_string(),
            result: Ok(observation(vec![element("0.1", "Save")])),
        },
    );
    let acting = transition(
        &observed.state,
        &Event::DecisionMade {
            run_id: "run-1".to_string(),
            result: Ok(Decision::Act(Action::Press {
                element_id: "0.1".to_string(),
            })),
        },
    );
    let verifying = transition(
        &acting.state,
        &Event::ActionPerformed {
            run_id: "run-1".to_string(),
            result: Ok(()),
        },
    );
    assert!(matches!(verifying.state, State::Verifying(_)));
    assert!(matches!(
        verifying.effects.as_slice(),
        [Effect::Verify { .. }]
    ));

    let verified = transition(
        &verifying.state,
        &Event::ActionVerified {
            run_id: "run-1".to_string(),
            result: Ok(observation(vec![element("0.1", "Saved")])),
        },
    );
    assert!(matches!(verified.state, State::Running(_)));
    assert!(matches!(
        verified.effects.as_slice(),
        [Effect::Decide { step: 1, .. }]
    ));
}

#[test]
fn accessibility_poor_screens_request_one_vision_observation() {
    let started = transition(&State::Idle, &Event::Start(request()));
    let observed = transition(
        &started.state,
        &Event::ObservationCaptured {
            run_id: "run-1".to_string(),
            result: Ok(observation(Vec::new())),
        },
    );
    let State::Running(run) = &observed.state else {
        panic!("expected running state");
    };
    assert_eq!(run.vision_requested_step, Some(0));
    assert_eq!(
        observed.effects,
        vec![Effect::Observe {
            run_id: "run-1".to_string(),
            target_process_name: None,
            include_screenshot: true,
        }]
    );
}

#[test]
fn vision_click_choices_use_the_screenshot_dimensions() {
    let mut observation = observation(Vec::new());
    observation.screenshot_size = Some((2000, 1000));
    assert_eq!(
        decision_for_choice("click:500,250", &request(), &observation),
        Decision::Act(Action::ClickPoint {
            x: 1000.0,
            y: 250.0,
        })
    );
}

#[test]
fn runtime_executes_decisions_and_returns_the_final_message() {
    let actions = Arc::new(Mutex::new(Vec::new()));
    let actors = actors(
        vec![
            Decision::Act(Action::Press {
                element_id: "0.1".to_string(),
            }),
            Decision::Done("Saved".to_string()),
        ],
        Arc::clone(&actions),
    );
    let result = run(request(), &actors, Arc::new(|_, _| false));
    assert_eq!(result, Ok("Saved".to_string()));
    assert_eq!(
        *actions.lock().expect("action lock"),
        vec![Action::Press {
            element_id: "0.1".to_string(),
        }]
    );
}

#[test]
fn runtime_uses_confirmation_for_consequential_actions() {
    let actions = Arc::new(Mutex::new(Vec::new()));
    let actors = actors(
        vec![
            Decision::Act(Action::Press {
                element_id: "0.1".to_string(),
            }),
            Decision::Done("Sent".to_string()),
        ],
        Arc::clone(&actions),
    );
    let mut request = request();
    request.goal = "Send the message".to_string();
    let result = run(request, &actors, Arc::new(|risk, _| risk == Risk::Send));
    assert_eq!(result, Ok("Sent".to_string()));
}

#[test]
fn decision_criteria_and_choices_cover_native_actions() {
    let criteria = decision_criteria(
        &observation(vec![element("0.1", "Go")]),
        &["query".to_string()],
    );
    assert_eq!(
        criteria.get("press:0.1").map(String::as_str),
        Some("Press Go")
    );
    assert_eq!(
        criteria.get("type:query").map(String::as_str),
        Some("Type the query input")
    );
    assert_eq!(
        decision_for_choice(
            "press:0.1",
            &request(),
            &observation(vec![element("0.1", "Go")])
        ),
        Decision::Act(Action::Press {
            element_id: "0.1".to_string(),
        })
    );
    assert_eq!(
        decision_for_choice(
            "set:0.1:query",
            &request(),
            &observation(vec![element("0.1", "Go")])
        ),
        Decision::Act(Action::SetValue {
            element_id: "0.1".to_string(),
            value: "swift".to_string(),
        })
    );
}
