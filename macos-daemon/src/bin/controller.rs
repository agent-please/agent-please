use std::error::Error;
use std::io;

use agent_please_daemon_auth::AuthSession;
use agent_please_daemon_protocol::{
    CommandEnvelope, ControllerCommand, DaemonEvent, TaskId, TaskState,
};
use agent_please_daemon_transport::{PeerRole, RelayConfiguration, RelayEvent, connect};
use tokio::sync::mpsc;
use uuid::Uuid;

fn required_environment(name: &str) -> io::Result<String> {
    std::env::var(name).map_err(|_| {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("{name} is required for the development controller"),
        )
    })
}

fn development_session() -> io::Result<AuthSession> {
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
    agent_please_daemon_auth::load_session()
        .map_err(|error| io::Error::other(error.to_string()))?
        .ok_or_else(|| io::Error::other("Sign in with the daemon login command first."))
}

async fn run() -> Result<(), Box<dyn Error>> {
    let session = development_session()?;
    let configuration = RelayConfiguration {
        base_url: std::env::var("AGENT_PLEASE_API_BASE_URL")
            .unwrap_or_else(|_| "https://api.agentp.lease".to_string()),
        user_id: session.user_id,
        device_id: format!("controller-{}", Uuid::new_v4()),
        device_name: "Development Controller".to_string(),
        device_hostname: "Development Controller".to_string(),
        role: PeerRole::Controller,
        auth_token: session.token,
    };
    let target_device_id = required_environment("AGENT_PLEASE_TARGET_DEVICE_ID")?;
    let goal = std::env::var("AGENT_PLEASE_GOAL")
        .unwrap_or_else(|_| "echo a vertical-slice task".to_string());
    let task_id = TaskId::new();
    let (events, mut event_receiver) = mpsc::channel(256);
    let relay = connect(configuration, events).await?;
    while let Some(event) = event_receiver.recv().await {
        match event {
            RelayEvent::Connected => {
                relay.send_command(
                    Some(&target_device_id),
                    CommandEnvelope::new(
                        ControllerCommand::TaskStart { goal: goal.clone() },
                        Some(task_id),
                    ),
                )?;
                relay.send_command(
                    Some(&target_device_id),
                    CommandEnvelope::new(
                        ControllerCommand::Subscribe {
                            after_sequence: Some(0),
                        },
                        None,
                    ),
                )?;
            }
            RelayEvent::Event { envelope, .. } => {
                if envelope.task_id != Some(task_id) {
                    continue;
                }
                println!("{envelope:#?}");
                if let DaemonEvent::TaskSnapshot(snapshot) = &envelope.event
                    && matches!(
                        snapshot.state,
                        TaskState::Succeeded | TaskState::Failed | TaskState::Stopped
                    )
                {
                    break;
                }
            }
            RelayEvent::Error { code, message } => {
                eprintln!("relay error {code}: {message}");
            }
            RelayEvent::Disconnected { reason } => {
                eprintln!("relay disconnected: {reason:?}");
                break;
            }
            _ => {}
        }
    }
    relay.close().await;
    Ok(())
}

fn main() {
    let runtime = match tokio::runtime::Builder::new_current_thread()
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
        eprintln!("controller failed: {error}");
        std::process::exit(1);
    }
}
