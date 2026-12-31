use std::env;
use std::error::Error;
use std::io;
use std::path::Path;
use std::process::Command;

fn task_name() -> String {
    let mut name = "AgentPleaseDaemon".to_string();
    if env::var("AGENT_PLEASE_DAEMON_CHANNEL").as_deref() == Ok("debug") {
        name.push_str("Debug");
    }
    name
}

fn channel_argument() -> &'static str {
    if env::var("AGENT_PLEASE_DAEMON_CHANNEL").as_deref() == Ok("debug") {
        "--debug"
    } else {
        "--production"
    }
}

fn task_command(executable: &Path) -> String {
    let mut command = format!(
        "\"{}\" {} --data-dir \"{}\" --api-base-url \"{}\" --web-base-url \"{}\"",
        executable.display(),
        channel_argument(),
        crate::data_directory().display(),
        crate::api_base_url(),
        crate::web_base_url(),
    );
    if let Some(device_name) = crate::custom_device_name() {
        command.push_str(&format!(
            " --device-name \"{}\"",
            device_name.replace('\\', "\\\\").replace('"', "\\\"")
        ));
    }
    command
}

fn schtasks(arguments: &[&str]) -> Result<(), Box<dyn Error>> {
    let status = Command::new("schtasks").args(arguments).status()?;
    if !status.success() {
        return Err(io::Error::other(format!(
            "schtasks {} failed with status {status}",
            arguments.join(" ")
        ))
        .into());
    }
    Ok(())
}

pub fn install() -> Result<(), Box<dyn Error>> {
    let executable = env::current_exe()?;
    let task_command = task_command(&executable);
    let _ = Command::new("schtasks")
        .args(["/End", "/TN", &task_name()])
        .status();
    schtasks(&[
        "/Create",
        "/F",
        "/TN",
        &task_name(),
        "/SC",
        "ONLOGON",
        "/TR",
        &task_command,
        "/RL",
        "LIMITED",
        "/IT",
    ])?;
    schtasks(&["/Run", "/TN", &task_name()])?;
    println!("Installed the Agent Please logon task for the current user.");
    Ok(())
}

pub fn uninstall() -> Result<(), Box<dyn Error>> {
    let _ = Command::new("schtasks")
        .args(["/End", "/TN", &task_name()])
        .status();
    let _ = Command::new("schtasks")
        .args(["/Delete", "/F", "/TN", &task_name()])
        .status();
    println!("Removed the Agent Please logon task.");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn logon_task_uses_an_interactive_non_elevated_process() {
        let command = task_command(Path::new(
            "C:\\Users\\Test User\\AppData\\Local\\AgentPlease\\agent-please-daemon.exe",
        ));

        assert!(command.starts_with(
            "\"C:\\Users\\Test User\\AppData\\Local\\AgentPlease\\agent-please-daemon.exe\" --production --data-dir"
        ));
        assert!(command.contains("--api-base-url"));
        assert!(command.contains("--web-base-url"));
    }

    #[test]
    fn logon_task_is_scoped_to_the_user_session() {
        assert_eq!(task_name(), "AgentPleaseDaemon");
    }
}
