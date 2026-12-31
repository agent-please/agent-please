use std::env;
use std::error::Error;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

fn service_name() -> String {
    if env::var("AGENT_PLEASE_DAEMON_CHANNEL").as_deref() == Ok("debug") {
        "agent-please-daemon-debug.service".to_string()
    } else {
        "agent-please-daemon.service".to_string()
    }
}

fn service_path() -> PathBuf {
    Path::new("/etc/systemd/system").join(service_name())
}

fn channel_argument() -> &'static str {
    if env::var("AGENT_PLEASE_DAEMON_CHANNEL").as_deref() == Ok("debug") {
        "--debug"
    } else {
        "--production"
    }
}

fn systemd_argument(value: &str) -> String {
    if value
        .chars()
        .any(|character| character.is_whitespace() || character == '"' || character == '\\')
    {
        format!("\"{}\"", value.replace('\\', "\\\\").replace('"', "\\\""))
    } else {
        value.to_string()
    }
}

fn service_arguments() -> String {
    let mut arguments = vec![
        channel_argument().to_string(),
        "--data-dir".to_string(),
        crate::data_directory().display().to_string(),
        "--api-base-url".to_string(),
        crate::api_base_url(),
        "--web-base-url".to_string(),
        crate::web_base_url(),
    ];
    if let Some(device_name) = crate::custom_device_name() {
        arguments.push("--device-name".to_string());
        arguments.push(device_name);
    }
    arguments
        .iter()
        .map(|argument| systemd_argument(argument))
        .collect::<Vec<_>>()
        .join(" ")
}

fn service_unit(executable: &Path, username: &str, uid: &str) -> String {
    format!(
        "[Unit]\n\
         Description=Agent Please daemon\n\
         After=network-online.target\n\
         Wants=network-online.target\n\
         \n\
         [Service]\n\
         User={username}\n\
         Environment=HOME=/home/{username}\n\
         Environment=XDG_RUNTIME_DIR=/run/user/{uid}\n\
         Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus\n\
         ExecStart={} {}\n\
         Restart=always\n\
         RestartSec=5\n\
         \n\
         [Install]\n\
         WantedBy=multi-user.target\n",
        systemd_argument(&executable.display().to_string()),
        service_arguments(),
    )
}

fn service_user() -> Result<(String, String), Box<dyn Error>> {
    let username = env::var("SUDO_USER")
        .map_err(|_| io::Error::other("install the system service with sudo"))?;
    let output = Command::new("id").arg("-u").arg(&username).output()?;
    if !output.status.success() {
        return Err(io::Error::other("could not determine the service user's id").into());
    }
    let uid = String::from_utf8(output.stdout)?.trim().to_string();
    Ok((username, uid))
}

fn systemctl(arguments: &[&str]) -> Result<(), Box<dyn Error>> {
    let status = Command::new("systemctl").args(arguments).status()?;
    if !status.success() {
        return Err(io::Error::other(format!(
            "systemctl {} failed with status {status}",
            arguments.join(" ")
        ))
        .into());
    }
    Ok(())
}

pub fn install() -> Result<(), Box<dyn Error>> {
    let (username, uid) = service_user()?;
    let executable = env::current_exe()?;
    fs::write(service_path(), service_unit(&executable, &username, &uid))?;
    systemctl(&["daemon-reload"])?;
    systemctl(&["enable", "--now", &service_name()])?;
    println!("Installed the Agent Please system service for {username}.");
    Ok(())
}

pub fn uninstall() -> Result<(), Box<dyn Error>> {
    service_user()?;
    let _ = Command::new("systemctl")
        .args(["disable", "--now", &service_name()])
        .status();
    let path = service_path();
    if path.exists() {
        fs::remove_file(path)?;
    }
    let _ = Command::new("systemctl").arg("daemon-reload").status();
    println!("Removed the Agent Please system service.");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn system_service_runs_as_the_requesting_user() {
        let unit = service_unit(
            Path::new("/home/test/.local/bin/agent-please-daemon"),
            "test",
            "1000",
        );

        assert!(unit.contains("User=test"));
        assert!(unit.contains("XDG_RUNTIME_DIR=/run/user/1000"));
        assert!(unit.contains("DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus"));
        assert!(unit.contains("WantedBy=multi-user.target"));
        assert!(unit.contains("ExecStart=/home/test/.local/bin/agent-please-daemon --production"));
        assert!(!unit.contains("AUTH_TOKEN"));
    }

    #[test]
    fn executable_paths_with_spaces_are_quoted_for_systemd() {
        assert_eq!(
            systemd_argument("/home/test/Agent Please/agent-please-daemon"),
            "\"/home/test/Agent Please/agent-please-daemon\""
        );
        assert_eq!(
            systemd_argument("/home/test/.local/bin/agent-please-daemon"),
            "/home/test/.local/bin/agent-please-daemon"
        );
    }
}
