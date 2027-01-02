use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::time::Duration;

use agent_please_daemon_protocol::DaemonEvent;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::daemon_machine::DaemonCore;
use crate::status::DaemonStatusTracker;

pub const CURRENT_RELEASE_VERSION: &str = match option_env!("AGENT_PLEASE_DAEMON_RELEASE_VERSION") {
    Some(version) => version,
    None => "dev",
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DaemonRelease {
    pub version: String,
    pub tag: String,
    pub release_url: String,
}

pub trait DaemonUpdater: Send + Sync {
    fn check_latest_release(&self) -> Result<Option<DaemonRelease>, String>;
    fn install_release(&self, tag: &str) -> Result<(), String>;
    fn restart(&self);
}

pub struct NoopUpdater;

impl DaemonUpdater for NoopUpdater {
    fn check_latest_release(&self) -> Result<Option<DaemonRelease>, String> {
        Ok(None)
    }

    fn install_release(&self, _tag: &str) -> Result<(), String> {
        Err("updates are not supported by this daemon".to_string())
    }

    fn restart(&self) {}
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdateCheckState {
    Idle,
    Checking,
    Available(DaemonRelease),
    Waiting,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdateCheckEvent {
    Start,
    ReleaseFound(DaemonRelease),
    NoRelease,
    PublishCompleted,
    TimerElapsed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdateCheckEffect {
    CheckLatestRelease,
    PublishUpdateAvailable,
    ScheduleNextCheck,
}

pub struct UpdateCheckMachine;

impl UpdateCheckMachine {
    pub fn transition(
        state: &UpdateCheckState,
        event: UpdateCheckEvent,
    ) -> (UpdateCheckState, Vec<UpdateCheckEffect>) {
        match (state, event) {
            (UpdateCheckState::Idle, UpdateCheckEvent::Start) => (
                UpdateCheckState::Checking,
                vec![UpdateCheckEffect::CheckLatestRelease],
            ),
            (UpdateCheckState::Checking, UpdateCheckEvent::ReleaseFound(release)) => (
                UpdateCheckState::Available(release),
                vec![UpdateCheckEffect::PublishUpdateAvailable],
            ),
            (UpdateCheckState::Checking, UpdateCheckEvent::NoRelease) => (
                UpdateCheckState::Waiting,
                vec![UpdateCheckEffect::ScheduleNextCheck],
            ),
            (UpdateCheckState::Available(_), UpdateCheckEvent::PublishCompleted) => (
                UpdateCheckState::Waiting,
                vec![UpdateCheckEffect::ScheduleNextCheck],
            ),
            (UpdateCheckState::Waiting, UpdateCheckEvent::TimerElapsed) => (
                UpdateCheckState::Checking,
                vec![UpdateCheckEffect::CheckLatestRelease],
            ),
            (state, _) => (state.clone(), Vec::new()),
        }
    }
}

pub(crate) fn version_number(value: &str) -> Option<u64> {
    value
        .strip_prefix("daemon-v")
        .unwrap_or(value)
        .parse::<u64>()
        .ok()
}

fn update_event_is_newer_than(event: &DaemonEvent, current_version: &str) -> bool {
    let version = match event {
        DaemonEvent::UpdateAvailable { version, .. }
        | DaemonEvent::UpdateInstalling { version }
        | DaemonEvent::UpdateInstalled { version }
        | DaemonEvent::UpdateFailed { version, .. } => version,
        _ => return true,
    };
    match (version_number(version), version_number(current_version)) {
        (Some(candidate), Some(current)) => candidate > current,
        _ => false,
    }
}

pub(crate) fn update_event_is_current(event: &DaemonEvent) -> bool {
    update_event_is_newer_than(event, CURRENT_RELEASE_VERSION)
}

pub fn check_latest_release() -> Result<Option<DaemonRelease>, String> {
    let Some(current_version) = version_number(CURRENT_RELEASE_VERSION) else {
        return Ok(None);
    };
    let agent = ureq::Agent::new_with_config(
        ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(20)))
            .build(),
    );
    let mut response = agent
        .get("https://api.github.com/repos/agent-please/agent-please/releases/latest")
        .header("User-Agent", "agent-please-daemon")
        .header("Accept", "application/vnd.github+json")
        .call()
        .map_err(|error| format!("could not check for daemon updates: {error}"))?;
    let body = response
        .body_mut()
        .read_to_string()
        .map_err(|error| format!("could not read the daemon update response: {error}"))?;
    let payload: serde_json::Value = serde_json::from_str(&body)
        .map_err(|error| format!("could not parse the daemon update response: {error}"))?;
    let tag = payload
        .get("tag_name")
        .and_then(serde_json::Value::as_str)
        .ok_or_else(|| "the daemon update response did not include a release".to_string())?;
    let Some(latest_version) = version_number(tag) else {
        return Err(format!("the latest daemon release tag is invalid: {tag}"));
    };
    if latest_version <= current_version {
        return Ok(None);
    }
    let release_url = payload
        .get("html_url")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("https://github.com/agent-please/agent-please/releases")
        .to_string();
    Ok(Some(DaemonRelease {
        version: latest_version.to_string(),
        tag: tag.to_string(),
        release_url,
    }))
}

fn download_file(url: &str, destination: &Path) -> Result<(), String> {
    let agent = ureq::Agent::new_with_config(
        ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(120)))
            .build(),
    );
    let mut response = agent
        .get(url)
        .header("User-Agent", "agent-please-daemon")
        .call()
        .map_err(|error| format!("could not download {url}: {error}"))?;
    let mut file = fs::File::create(destination)
        .map_err(|error| format!("could not create {}: {error}", destination.display()))?;
    let mut reader = response.body_mut().as_reader();
    std::io::copy(&mut reader, &mut file)
        .map_err(|error| format!("could not write {}: {error}", destination.display()))?;
    Ok(())
}

fn sha256(path: &Path) -> Result<String, String> {
    let mut file = fs::File::open(path)
        .map_err(|error| format!("could not open {}: {error}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let count = file
            .read(&mut buffer)
            .map_err(|error| format!("could not read {}: {error}", path.display()))?;
        if count == 0 {
            break;
        }
        hasher.update(&buffer[..count]);
    }
    Ok(hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

pub fn download_and_extract(tag: &str, asset: &str) -> Result<PathBuf, String> {
    let nonce = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|error| format!("could not create an update directory: {error}"))?
        .as_millis();
    let directory = std::env::temp_dir().join(format!(
        "agent-please-update-{}-{nonce}",
        std::process::id()
    ));
    fs::create_dir_all(&directory)
        .map_err(|error| format!("could not create {}: {error}", directory.display()))?;

    let base_url =
        format!("https://github.com/agent-please/agent-please/releases/download/{tag}/{asset}");
    let archive = directory.join(asset);
    download_file(&base_url, &archive)?;
    let checksum_path = directory.join(format!("{asset}.sha256"));
    download_file(&format!("{base_url}.sha256"), &checksum_path)?;
    let expected_checksum = fs::read_to_string(&checksum_path)
        .map_err(|error| format!("could not read the update checksum: {error}"))?
        .split_whitespace()
        .next()
        .unwrap_or_default()
        .to_string();
    let actual_checksum = sha256(&archive)?;
    if expected_checksum != actual_checksum {
        return Err(format!(
            "update checksum verification failed for {asset}: expected {expected_checksum}, got {actual_checksum}"
        ));
    }

    let extracted = directory.join("extracted");
    fs::create_dir_all(&extracted)
        .map_err(|error| format!("could not create {}: {error}", extracted.display()))?;
    let status = Command::new("tar")
        .arg("-xf")
        .arg(&archive)
        .arg("-C")
        .arg(&extracted)
        .status()
        .map_err(|error| format!("could not extract the update: {error}"))?;
    if !status.success() {
        return Err(format!(
            "could not extract the update: tar exited with {status}"
        ));
    }
    Ok(extracted)
}

pub fn verify_codesign(path: &Path) -> Result<(), String> {
    let output = Command::new("codesign")
        .arg("--verify")
        .arg("--strict")
        .arg("--verbose=2")
        .arg(path)
        .output()
        .map_err(|error| format!("could not verify the update signature: {error}"))?;
    if !output.status.success() {
        return Err(format!(
            "update signature verification failed: {}",
            String::from_utf8_lossy(&output.stderr)
        ));
    }
    Ok(())
}

pub fn replace_application_bundle(source: &Path, destination: &Path) -> Result<(), String> {
    let parent = destination
        .parent()
        .ok_or_else(|| "the status application has no parent directory".to_string())?;
    fs::create_dir_all(parent)
        .map_err(|error| format!("could not create {}: {error}", parent.display()))?;
    let name = destination
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| "the status application path is invalid".to_string())?;
    let staged = parent.join(format!("{name}.update"));
    let backup = parent.join(format!("{name}.previous"));
    if staged.exists() {
        fs::remove_dir_all(&staged)
            .map_err(|error| format!("could not clear {}: {error}", staged.display()))?;
    }
    let status = Command::new("ditto")
        .arg(source)
        .arg(&staged)
        .status()
        .map_err(|error| format!("could not stage the status application: {error}"))?;
    if !status.success() {
        return Err(format!(
            "could not stage the status application: ditto exited with {status}"
        ));
    }
    if backup.exists() {
        fs::remove_dir_all(&backup)
            .map_err(|error| format!("could not clear {}: {error}", backup.display()))?;
    }
    if destination.exists() {
        fs::rename(destination, &backup)
            .map_err(|error| format!("could not move the old status application aside: {error}"))?;
    }
    fs::rename(&staged, destination)
        .map_err(|error| format!("could not install the status application: {error}"))?;
    if backup.exists() {
        let _ = fs::remove_dir_all(&backup);
    }
    Ok(())
}

pub fn replace_current_executable(new_binary: &Path) -> Result<(), String> {
    let current = std::env::current_exe()
        .map_err(|error| format!("could not locate the running daemon: {error}"))?;
    let parent = current
        .parent()
        .ok_or_else(|| "the running daemon has no parent directory".to_string())?;
    let staged = parent.join("agent-please-daemon.update");
    fs::copy(new_binary, &staged)
        .map_err(|error| format!("could not stage the updated daemon: {error}"))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&staged, fs::Permissions::from_mode(0o755))
            .map_err(|error| format!("could not make the updated daemon executable: {error}"))?;
    }

    #[cfg(windows)]
    {
        let previous = parent.join("agent-please-daemon.previous.exe");
        let _ = fs::remove_file(&previous);
        fs::rename(&current, &previous)
            .map_err(|error| format!("could not move the running daemon aside: {error}"))?;
    }

    fs::rename(&staged, &current)
        .map_err(|error| format!("could not replace the running daemon: {error}"))?;
    Ok(())
}

pub fn restart_daemon() {
    #[cfg(windows)]
    {
        if let Ok(executable) = std::env::current_exe() {
            let arguments = std::env::args_os().skip(1).collect::<Vec<_>>();
            let _ = Command::new(executable).args(arguments).spawn();
        }
    }
    std::thread::spawn(|| {
        std::thread::sleep(Duration::from_secs(2));
        std::process::exit(0);
    });
}

pub fn spawn_update_checker(
    core: DaemonCore,
    updater: Arc<dyn DaemonUpdater>,
    status: DaemonStatusTracker,
) {
    tokio::spawn(async move {
        let mut state = UpdateCheckState::Idle;
        let mut pending_events = vec![UpdateCheckEvent::Start];
        loop {
            let mut effects = Vec::new();
            for event in pending_events.drain(..) {
                let (next_state, next_effects) = UpdateCheckMachine::transition(&state, event);
                state = next_state;
                effects.extend(next_effects);
            }
            for effect in effects {
                match effect {
                    UpdateCheckEffect::CheckLatestRelease => {
                        let updater = Arc::clone(&updater);
                        let result =
                            tokio::task::spawn_blocking(move || updater.check_latest_release())
                                .await;
                        pending_events.push(match result {
                            Ok(Ok(Some(release))) => UpdateCheckEvent::ReleaseFound(release),
                            _ => UpdateCheckEvent::NoRelease,
                        });
                    }
                    UpdateCheckEffect::PublishUpdateAvailable => {
                        if let UpdateCheckState::Available(release) = &state {
                            status.set_available_update(Some(release.clone()));
                            let _ = core
                                .publish_external(DaemonEvent::UpdateAvailable {
                                    version: release.version.clone(),
                                    tag: release.tag.clone(),
                                    release_url: release.release_url.clone(),
                                })
                                .await;
                        }
                        pending_events.push(UpdateCheckEvent::PublishCompleted);
                    }
                    UpdateCheckEffect::ScheduleNextCheck => {
                        tokio::time::sleep(Duration::from_secs(6 * 60 * 60)).await;
                        pending_events.push(UpdateCheckEvent::TimerElapsed);
                    }
                }
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn release() -> DaemonRelease {
        DaemonRelease {
            version: "77".to_string(),
            tag: "daemon-v77".to_string(),
            release_url: "https://example.com/releases/daemon-v77".to_string(),
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn application_bundle_replacement_swaps_the_installed_copy() {
        let directory = tempfile::tempdir().unwrap();
        let source = directory.path().join("Source.app");
        let destination = directory
            .path()
            .join("Applications/Agent Please Daemon Status.app");
        fs::create_dir_all(source.join("Contents")).unwrap();
        fs::create_dir_all(destination.join("Contents")).unwrap();
        fs::write(source.join("Contents/marker"), "new").unwrap();
        fs::write(destination.join("Contents/marker"), "old").unwrap();

        replace_application_bundle(&source, &destination).unwrap();

        assert_eq!(
            fs::read_to_string(destination.join("Contents/marker")).unwrap(),
            "new"
        );
        assert!(!directory.path().join("Applications/Source.app").exists());
    }

    #[test]
    fn update_check_machine_publishes_once_then_waits() {
        let (state, effects) =
            UpdateCheckMachine::transition(&UpdateCheckState::Idle, UpdateCheckEvent::Start);
        assert_eq!(state, UpdateCheckState::Checking);
        assert_eq!(effects, vec![UpdateCheckEffect::CheckLatestRelease]);

        let (state, effects) =
            UpdateCheckMachine::transition(&state, UpdateCheckEvent::ReleaseFound(release()));
        assert_eq!(state, UpdateCheckState::Available(release()));
        assert_eq!(effects, vec![UpdateCheckEffect::PublishUpdateAvailable]);

        let (state, effects) =
            UpdateCheckMachine::transition(&state, UpdateCheckEvent::PublishCompleted);
        assert_eq!(state, UpdateCheckState::Waiting);
        assert_eq!(effects, vec![UpdateCheckEffect::ScheduleNextCheck]);

        let (state, effects) =
            UpdateCheckMachine::transition(&state, UpdateCheckEvent::TimerElapsed);
        assert_eq!(state, UpdateCheckState::Checking);
        assert_eq!(effects, vec![UpdateCheckEffect::CheckLatestRelease]);
    }

    #[test]
    fn update_check_machine_waits_when_current() {
        let (state, effects) = UpdateCheckMachine::transition(
            &UpdateCheckState::Checking,
            UpdateCheckEvent::NoRelease,
        );
        assert_eq!(state, UpdateCheckState::Waiting);
        assert_eq!(effects, vec![UpdateCheckEffect::ScheduleNextCheck]);
    }

    #[test]
    fn version_numbers_accept_release_tags() {
        assert_eq!(version_number("daemon-v77"), Some(77));
        assert_eq!(version_number("77"), Some(77));
        assert_eq!(version_number("dev"), None);
    }
}
