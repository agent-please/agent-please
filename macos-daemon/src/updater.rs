use std::path::PathBuf;

use agent_please_daemon_runtime::{
    DaemonRelease, DaemonUpdater, check_latest_release, download_and_extract,
    replace_application_bundle, replace_current_executable, restart_daemon, verify_codesign,
};

fn status_application_destination() -> Result<PathBuf, String> {
    let home = std::env::var("HOME")
        .map_err(|_| "could not locate the user's Applications directory".to_string())?;
    Ok(PathBuf::from(home)
        .join("Applications")
        .join("Agent Please Daemon Status.app"))
}

pub struct PlatformUpdater;

impl DaemonUpdater for PlatformUpdater {
    fn check_latest_release(&self) -> Result<Option<DaemonRelease>, String> {
        check_latest_release()
    }

    fn install_release(&self, tag: &str) -> Result<(), String> {
        if !cfg!(target_arch = "aarch64") {
            return Err("this macOS daemon supports Apple Silicon only".to_string());
        }
        let extracted = download_and_extract(tag, "agent-please-daemon-macos-aarch64.tar.gz")?;
        let daemon = extracted.join("agent-please-daemon");
        let status_application = extracted.join("Agent Please Daemon Status.app");
        verify_codesign(&daemon)?;
        if status_application.exists() {
            verify_codesign(&status_application)?;
            replace_application_bundle(&status_application, &status_application_destination()?)?;
        }
        replace_current_executable(&daemon)
    }

    fn restart(&self) {
        restart_daemon();
    }
}
