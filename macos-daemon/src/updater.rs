use agent_please_daemon_runtime::{
    DaemonRelease, DaemonUpdater, check_latest_release, download_and_extract,
    replace_current_executable, restart_daemon,
};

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
        replace_current_executable(&extracted.join("agent-please-daemon"))
    }

    fn restart(&self) {
        restart_daemon();
    }
}
