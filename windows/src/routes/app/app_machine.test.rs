use super::{AppMachine, Destination, Event};

#[test]
fn navigation_selects_a_single_destination() {
    let mut machine = AppMachine::new();
    assert_eq!(machine.state.destination, Destination::Home);
    machine.send(Event::DestinationSelected(Destination::Settings));
    assert_eq!(machine.state.destination, Destination::Settings);
}
