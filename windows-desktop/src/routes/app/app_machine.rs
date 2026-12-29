#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Destination {
    Home,
    Live,
    History,
    Billing,
    Settings,
    LinkDevice,
}

impl Destination {
    pub const ALL: [Self; 6] = [
        Self::Home,
        Self::Live,
        Self::History,
        Self::Billing,
        Self::Settings,
        Self::LinkDevice,
    ];

    pub fn title(self) -> &'static str {
        match self {
            Self::Home => "Home",
            Self::Live => "Live conversation",
            Self::History => "History",
            Self::Billing => "Credits and billing",
            Self::Settings => "Settings",
            Self::LinkDevice => "Link a device",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct State {
    pub destination: Destination,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    DestinationSelected(Destination),
}

pub struct AppMachine {
    pub state: State,
}

impl AppMachine {
    pub fn new() -> Self {
        Self {
            state: State {
                destination: Destination::Home,
            },
        }
    }

    pub fn transition(_state: &State, event: &Event) -> State {
        match event {
            Event::DestinationSelected(destination) => State {
                destination: *destination,
            },
        }
    }

    pub fn send(&mut self, event: Event) {
        self.state = Self::transition(&self.state, &event);
    }
}

impl Default for AppMachine {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
#[path = "app_machine.test.rs"]
mod tests;
