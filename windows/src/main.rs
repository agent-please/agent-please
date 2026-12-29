#![cfg_attr(target_os = "windows", windows_subsystem = "windows")]

#[cfg(target_os = "windows")]
mod platform {
    use agent_please_windows::routes::app::app_screen::AppScreen;
    use windows_reactor::App;

    pub fn run() {
        App::run_component::<AppScreen>(()).unwrap();
    }
}

#[cfg(target_os = "windows")]
fn main() {
    platform::run();
}

#[cfg(not(target_os = "windows"))]
fn main() {
    eprintln!("Agent Please for Windows must be built on Windows.");
}
