use std::env;
use std::error::Error;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

const LAUNCH_AGENT_LABEL: &str = "com.atmzaiinformationtechnologyltd.agentplease.daemon";

fn launch_agent_label() -> String {
    let mut label = LAUNCH_AGENT_LABEL.to_string();
    if env::var("AGENT_PLEASE_DAEMON_CHANNEL").as_deref() == Ok("debug") {
        label.push_str(".debug");
    }
    label
}

fn channel_argument() -> &'static str {
    if env::var("AGENT_PLEASE_DAEMON_CHANNEL").as_deref() == Ok("debug") {
        "--debug"
    } else {
        "--production"
    }
}

fn profile_arguments() -> String {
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
        .into_iter()
        .map(|argument| format!("        <string>{}</string>", xml_escape(&argument)))
        .collect::<Vec<_>>()
        .join("\n")
}

fn launch_agents_directory() -> PathBuf {
    let home = env::var("HOME").unwrap_or_else(|_| ".".to_string());
    PathBuf::from(home).join("Library").join("LaunchAgents")
}

fn launch_agent_path() -> PathBuf {
    launch_agents_directory().join(format!("{}.plist", launch_agent_label()))
}

fn log_directory() -> PathBuf {
    crate::data_directory().join("logs")
}

fn xml_escape(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

fn launch_agent_plist(executable: &Path, log_directory: &Path) -> String {
    let executable = xml_escape(&executable.display().to_string());
    let standard_out = xml_escape(&log_directory.join("daemon.log").display().to_string());
    let standard_error = xml_escape(&log_directory.join("daemon.error.log").display().to_string());
    let profile_arguments = profile_arguments();
    let launch_agent_label = launch_agent_label();
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>{launch_agent_label}</string>
    <key>ProgramArguments</key>
    <array>
        <string>{executable}</string>
{profile_arguments}
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>{standard_out}</string>
    <key>StandardErrorPath</key>
    <string>{standard_error}</string>
</dict>
</plist>
"#
    )
}

fn user_id() -> Result<String, Box<dyn Error>> {
    let output = Command::new("id").arg("-u").output()?;
    if !output.status.success() {
        return Err(io::Error::other("could not determine the current user id").into());
    }
    Ok(String::from_utf8(output.stdout)?.trim().to_string())
}

fn launchctl(arguments: &[&str]) -> Result<(), Box<dyn Error>> {
    let status = Command::new("launchctl").args(arguments).status()?;
    if !status.success() {
        return Err(io::Error::other(format!(
            "launchctl {} failed with status {status}",
            arguments.join(" ")
        ))
        .into());
    }
    Ok(())
}

pub fn install() -> Result<(), Box<dyn Error>> {
    let executable = env::current_exe()?;
    let launch_agents_directory = launch_agents_directory();
    let log_directory = log_directory();
    fs::create_dir_all(&launch_agents_directory)?;
    fs::create_dir_all(&log_directory)?;
    let path = launch_agent_path();
    fs::write(&path, launch_agent_plist(&executable, &log_directory))?;

    let user_id = user_id()?;
    let domain = format!("gui/{user_id}");
    let service = format!("{domain}/{}", launch_agent_label());
    let _ = Command::new("launchctl")
        .args(["bootout", &service])
        .status();
    launchctl(&["bootstrap", &domain, &path.display().to_string()])?;
    launchctl(&["kickstart", "-k", &service])?;
    println!(
        "Installed the Agent Please LaunchAgent at {}.",
        path.display()
    );
    Ok(())
}

pub fn uninstall() -> Result<(), Box<dyn Error>> {
    let path = launch_agent_path();
    let user_id = user_id()?;
    let service = format!("gui/{user_id}/{}", launch_agent_label());
    let _ = Command::new("launchctl")
        .args(["bootout", &service])
        .status();
    if path.exists() {
        fs::remove_file(&path)?;
    }
    println!("Removed the Agent Please LaunchAgent.");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn launch_agent_points_at_the_installed_executable_and_logs() {
        let plist = launch_agent_plist(
            Path::new("/Users/test/Library/Application Support/Agent Please/agent-please-daemon"),
            Path::new("/Users/test/Library/Application Support/Agent Please/daemon/logs"),
        );

        assert!(
            plist
                .contains("<string>com.atmzaiinformationtechnologyltd.agentplease.daemon</string>")
        );
        assert!(plist.contains("<key>RunAtLoad</key>"));
        assert!(plist.contains("<key>KeepAlive</key>"));
        assert!(
            plist.contains(
                "/Users/test/Library/Application Support/Agent Please/agent-please-daemon"
            )
        );
        assert!(plist.contains("daemon.error.log"));
        assert!(!plist.contains("AUTH_TOKEN"));
    }

    #[test]
    fn launch_agent_escapes_xml_special_characters() {
        let plist = launch_agent_plist(
            Path::new("/tmp/Agent & <Please>/daemon"),
            Path::new("/tmp/logs"),
        );

        assert!(plist.contains("/tmp/Agent &amp; &lt;Please&gt;/daemon"));
        assert!(!plist.contains("/tmp/Agent & <Please>/daemon"));
    }
}
