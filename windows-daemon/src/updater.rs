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
        let architecture = match std::env::consts::ARCH {
            "x86_64" => "x86_64",
            "aarch64" => "aarch64",
            other => {
                return Err(format!(
                    "Windows daemon updates are not available for {other}"
                ));
            }
        };
        let asset = format!("agent-please-daemon-windows-{architecture}.zip");
        let extracted = download_and_extract(tag, &asset)?;
        replace_current_executable(&extracted.join("agent-please-daemon.exe"))
    }

    fn restart(&self) {
        restart_daemon();
    }
}
