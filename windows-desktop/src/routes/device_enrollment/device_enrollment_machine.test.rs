use super::{DeviceEnrollmentMachine, Effect, Event, StartedPairing, State};

fn pairing() -> StartedPairing {
    StartedPairing {
        code: "alpha bravo delta echo".to_string(),
        pairing_id: "pairing-1".to_string(),
        expires_at: 1_800_000_000_000.0,
        link: "https://agentp.lease/link#code=alpha%20bravo%20delta%20echo".to_string(),
    }
}

#[test]
fn pairing_starts_then_shows_the_code_and_waits() {
    let transition = DeviceEnrollmentMachine::transition(&State::Idle, &Event::PairingRequested);
    assert_eq!(transition.state, State::Starting);
    assert_eq!(transition.effects, vec![Effect::StartPairing]);

    let transition = DeviceEnrollmentMachine::transition(
        &transition.state,
        &Event::PairingStarted(Ok(pairing())),
    );
    assert_eq!(transition.state, State::Showing(pairing()));
    assert_eq!(
        transition.effects,
        vec![Effect::WaitForStatus {
            pairing_id: "pairing-1".to_string()
        }]
    );
}

#[test]
fn pairing_consumed_and_cancelled_are_terminal_until_dismissed() {
    let showing = State::Showing(pairing());
    let consumed = DeviceEnrollmentMachine::transition(
        &showing,
        &Event::StatusReceived(Ok("consumed".to_string())),
    );
    assert_eq!(consumed.state, State::Consumed(pairing()));

    let dismissed = DeviceEnrollmentMachine::transition(&consumed.state, &Event::Dismissed);
    assert_eq!(dismissed.state, State::Idle);
}

#[test]
fn cancel_requests_the_server_and_completes_locally() {
    let showing = State::Showing(pairing());
    let cancelling = DeviceEnrollmentMachine::transition(&showing, &Event::CancelRequested);
    assert_eq!(cancelling.state, State::Cancelling(pairing()));
    assert_eq!(
        cancelling.effects,
        vec![Effect::Cancel {
            pairing_id: "pairing-1".to_string()
        }]
    );

    let cancelled =
        DeviceEnrollmentMachine::transition(&cancelling.state, &Event::CancelCompleted(Ok(())));
    assert_eq!(cancelled.state, State::Cancelled(pairing()));
}
