use std::error::Error;
use std::fs;
use std::io;
use std::path::PathBuf;
use std::sync::Arc;

use agent_please_daemon_auth::{self, AuthConfiguration, AuthSession};
use agent_please_daemon_protocol::PROTOCOL_VERSION;
use agent_please_daemon_runtime::{
    DaemonNodeConfiguration, DeviceGrant, LocalToolExecutor, OwnedAgentRuntime,
    OwnedRuntimeConfiguration, run_desktop_daemon_with_updater,
};
use agent_please_daemon_transport::{PeerRole, RelayConfiguration};
use uuid::Uuid;

#[cfg(target_os = "macos")]
mod computer_use_actor;
mod platform;
mod service;
mod updater;

fn daemon_channel() -> String {
    if std::env::args().any(|argument| argument == "--debug") {
        return "debug".to_string();
    }
    std::env::var("AGENT_PLEASE_DAEMON_CHANNEL").unwrap_or_else(|_| "production".to_string())
}

fn data_directory_name() -> String {
    let mut name = "daemon".to_string();
    if daemon_channel() == "debug" {
        name.push_str("-debug");
    }
    name
}

fn argument_value(name: &str) -> Option<String> {
    let mut arguments = std::env::args().skip(1);
    while let Some(argument) = arguments.next() {
        if argument == name {
            return arguments.next();
        }
        if matches!(
            argument.as_str(),
            "--data-dir" | "--api-base-url" | "--web-base-url" | "--device-name"
        ) {
            let _ = arguments.next();
        }
    }
    None
}

pub(crate) fn api_base_url() -> String {
    argument_value("--api-base-url")
        .or_else(|| std::env::var("AGENT_PLEASE_API_BASE_URL").ok())
        .unwrap_or_else(|| "https://api.agentp.lease".to_string())
}

pub(crate) fn web_base_url() -> String {
    argument_value("--web-base-url")
        .or_else(|| std::env::var("AGENT_PLEASE_WEB_BASE_URL").ok())
        .unwrap_or_else(|| "https://agentp.lease".to_string())
}

pub(crate) fn custom_device_name() -> Option<String> {
    argument_value("--device-name")
        .or_else(|| std::env::var("AGENT_PLEASE_DEVICE_NAME").ok())
        .map(|name| name.trim().to_string())
        .filter(|name| !name.is_empty())
}

pub(crate) fn data_directory() -> PathBuf {
    if let Some(path) = argument_value("--data-dir") {
        return PathBuf::from(path);
    }
    if let Ok(path) = std::env::var("AGENT_PLEASE_DATA_DIR") {
        return PathBuf::from(path);
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());
    PathBuf::from(home)
        .join("Library")
        .join("Application Support")
        .join("agent-please")
        .join(data_directory_name())
}

fn device_id(data_directory: &PathBuf) -> io::Result<String> {
    fs::create_dir_all(data_directory)?;
    let path = data_directory.join("device-id");
    if let Ok(existing) = fs::read_to_string(&path) {
        let existing = existing.trim();
        if !existing.is_empty() {
            return Ok(existing.to_string());
        }
    }
    let identifier = Uuid::new_v4().to_string();
    fs::write(path, &identifier)?;
    Ok(identifier)
}

fn authenticated_session(api_base_url: &str) -> Result<AuthSession, Box<dyn Error>> {
    if let (Ok(token), Ok(user_id)) = (
        std::env::var("AGENT_PLEASE_AUTH_TOKEN"),
        std::env::var("AGENT_PLEASE_USER_ID"),
    ) {
        return Ok(AuthSession {
            token,
            user_id,
            expires_at: i64::MAX,
        });
    }
    if let Some(session) = agent_please_daemon_auth::load_session()?
        && !session.is_expired_now()
    {
        return Ok(session);
    }
    let configuration = AuthConfiguration {
        web_base_url: web_base_url(),
        api_base_url: api_base_url.to_string(),
    };
    Ok(agent_please_daemon_auth::login(&configuration)?)
}

fn command_argument() -> Option<String> {
    let mut arguments = std::env::args().skip(1);
    while let Some(argument) = arguments.next() {
        if matches!(
            argument.as_str(),
            "--data-dir" | "--api-base-url" | "--web-base-url" | "--device-name"
        ) {
            let _ = arguments.next();
        } else if !argument.starts_with("--") {
            return Some(argument);
        }
    }
    None
}

async fn run() -> Result<(), Box<dyn Error>> {
    let api_base_url = api_base_url();
    match command_argument().as_deref() {
        Some("logout") => {
            DeviceGrant::revoke(&data_directory())?;
            agent_please_daemon_auth::logout()?;
            println!("Signed out of Agent Please.");
            return Ok(());
        }
        Some("login") => {
            let configuration = AuthConfiguration {
                web_base_url: std::env::var("AGENT_PLEASE_WEB_BASE_URL")
                    .unwrap_or_else(|_| "https://agentp.lease".to_string()),
                api_base_url: api_base_url.clone(),
            };
            agent_please_daemon_auth::login(&configuration)?;
            println!("Signed in to Agent Please.");
            return Ok(());
        }
        Some("approve-remote-access") => {
            let session = agent_please_daemon_auth::load_session()?
                .filter(|session| !session.is_expired_now())
                .ok_or_else(|| {
                    io::Error::other("Sign in with `login` before granting remote access.")
                })?;
            let directory = data_directory();
            DeviceGrant::approve(
                &directory,
                &api_base_url,
                &session.user_id,
                &device_id(&directory)?,
            )?;
            println!(
                "Remote access approved for this device. Start or restart the daemon to use it."
            );
            return Ok(());
        }
        Some("revoke-remote-access") => {
            DeviceGrant::revoke(&data_directory())?;
            println!("Remote access revoked for this device.");
            return Ok(());
        }
        Some("install") => {
            service::install()?;
            return Ok(());
        }
        Some("uninstall") => {
            service::uninstall()?;
            return Ok(());
        }
        Some(command) => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("unknown command: {command}"),
            )
            .into());
        }
        None => {}
    }
    let data_directory = data_directory();
    let device_id = device_id(&data_directory)?;
    let session = authenticated_session(&api_base_url)?;
    let grant = DeviceGrant::load(&data_directory, &api_base_url, &session.user_id, &device_id)?;
    let hostname = platform::system_hostname().unwrap_or_else(|| "Mac".to_string());
    let device_name = custom_device_name().unwrap_or_else(|| hostname.clone());
    let configuration = DaemonNodeConfiguration {
        relay: RelayConfiguration {
            base_url: api_base_url.clone(),
            user_id: session.user_id.clone(),
            device_id,
            device_name,
            device_hostname: hostname,
            role: PeerRole::Desktop,
            auth_token: session.token.clone(),
        },
        journal_path: data_directory.join("daemon.sqlite3"),
    };
    let local_tools = LocalToolExecutor::new("sh".to_string(), "-c".to_string());
    #[cfg(target_os = "macos")]
    let tools = computer_use_actor::tool_executor(local_tools);
    #[cfg(not(target_os = "macos"))]
    let tools = Arc::new(local_tools);
    let runtime = OwnedAgentRuntime::new(
        OwnedRuntimeConfiguration {
            api_base_url,
            user_id: session.user_id,
            auth_token: session.token,
            auth_expires_at_milliseconds: session.expires_at,
            excluded_providers: Vec::new(),
            system_prompt: "You are Agent Please, a helpful desktop agent. Complete the user's goal directly and use available tools when needed.".to_string(),
        },
        tools,
        Arc::new(grant),
    );
    println!("Agent Please Daemon for macOS (protocol {PROTOCOL_VERSION}) is connecting");
    run_desktop_daemon_with_updater(
        configuration,
        Arc::new(runtime),
        Arc::new(updater::PlatformUpdater),
    )
    .await?;
    Ok(())
}

fn main() {
    #[cfg(target_os = "macos")]
    {
        let mut arguments = std::env::args().skip(1);
        if arguments.next().as_deref() == Some("permission-prompt") {
            let header = arguments.next().unwrap_or_default();
            let message = arguments.next().unwrap_or_default();
            let accepted = computer_use_actor::show_permission_rationale_dialog(&header, &message);
            std::process::exit(if accepted { 0 } else { 1 });
        }
    }
    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("failed to start the async runtime: {error}");
            std::process::exit(1);
        }
    };
    if let Err(error) = runtime.block_on(run()) {
        eprintln!("agent daemon failed: {error}");
        std::process::exit(1);
    }
}
