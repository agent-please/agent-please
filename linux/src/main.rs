use std::path::PathBuf;

use agent_please_linux::routes::app::app_screen::AgentPleaseScreen;
use agent_please_linux::routes::auth::auth_machine::{AuthConfiguration, AuthMachine};
use agent_please_linux::routes::home::home_machine::default_data_directory;
use agent_please_linux::shared::updates::update_machine::{UpdateConfiguration, UpdateMachine};
use directories::ProjectDirs;
use eframe::egui::ViewportBuilder;

fn main() -> eframe::Result<()> {
    let data_directory = default_data_directory();
    let cache_directory = ProjectDirs::from("", "", "agent-please")
        .map(|project_directories| project_directories.cache_dir().to_path_buf())
        .unwrap_or_else(|| PathBuf::from(".").join("agent-please-cache"));
    let configuration = AuthConfiguration::from_environment();
    let auth_machine = AuthMachine::new(configuration.clone());
    let update_machine = UpdateMachine::new(UpdateConfiguration::from_build(cache_directory));
    let native_options = eframe::NativeOptions {
        viewport: ViewportBuilder::default()
            .with_title("Agent Please")
            .with_app_id("dev.agentp.lease.desktop")
            .with_inner_size([1100.0, 780.0])
            .with_min_inner_size([720.0, 560.0]),
        centered: true,
        ..Default::default()
    };
    eframe::run_native(
        "Agent Please",
        native_options,
        Box::new(|_creation_context| {
            Ok(Box::new(AgentPleaseScreen::new(
                configuration,
                update_machine,
                auth_machine,
                data_directory,
            )))
        }),
    )
}
