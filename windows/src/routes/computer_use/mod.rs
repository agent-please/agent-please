pub mod computer_use_machine;
pub mod vision;
#[cfg(target_os = "windows")]
pub mod windows_computer_use;
#[cfg(target_os = "windows")]
pub use windows_computer_use::live_actors;

pub use computer_use_machine::{
    Action, Actors, AppIdentity, Decision, Effect, Element, Event, Observation, PendingAction,
    Rect, Request, Risk, Run, State, Transition, run, transition,
};

#[cfg(not(target_os = "windows"))]
pub fn live_actors(_api_base_url: String) -> Result<Actors, String> {
    Err("Computer use is only available in the Windows app.".to_string())
}
