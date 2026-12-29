pub mod computer_use_machine;
#[cfg(target_os = "linux")]
pub mod linux_computer_use;
pub mod vision;
#[cfg(target_os = "linux")]
pub use linux_computer_use::live_actors;

pub use computer_use_machine::{
    Action, Actors, AppIdentity, Decision, Effect, Element, Event, Observation, PendingAction,
    Rect, Request, Risk, Run, State, Transition, run, transition,
};

#[cfg(not(target_os = "linux"))]
pub fn live_actors(_api_base_url: String) -> Result<Actors, String> {
    Err("Computer use is only available in the Linux app.".to_string())
}
