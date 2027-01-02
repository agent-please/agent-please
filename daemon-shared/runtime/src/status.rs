use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::update_machine::DaemonRelease;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DaemonStatusSnapshot {
    pub version: String,
    pub pid: u32,
    pub started_at_ms: i64,
    pub device_name: String,
    pub hostname: String,
    pub relay_state: String,
    pub last_connected_at_ms: Option<i64>,
    pub last_error: Option<String>,
    pub active_task_count: usize,
    pub available_update: Option<DaemonRelease>,
    pub update_state: String,
    pub update_error: Option<String>,
}

#[derive(Clone)]
pub struct DaemonStatusTracker {
    snapshot: Arc<Mutex<DaemonStatusSnapshot>>,
}

impl DaemonStatusTracker {
    pub fn new(device_name: String, hostname: String) -> Self {
        Self {
            snapshot: Arc::new(Mutex::new(DaemonStatusSnapshot {
                version: crate::update_machine::CURRENT_RELEASE_VERSION.to_string(),
                pid: std::process::id(),
                started_at_ms: now_milliseconds(),
                device_name,
                hostname,
                relay_state: "connecting".to_string(),
                last_connected_at_ms: None,
                last_error: None,
                active_task_count: 0,
                available_update: None,
                update_state: "idle".to_string(),
                update_error: None,
            })),
        }
    }

    pub fn snapshot(&self) -> DaemonStatusSnapshot {
        self.snapshot
            .lock()
            .expect("daemon status lock poisoned")
            .clone()
    }

    pub fn set_relay_state(&self, relay_state: &str, last_error: Option<String>) {
        let mut snapshot = self.snapshot.lock().expect("daemon status lock poisoned");
        snapshot.relay_state = relay_state.to_string();
        if relay_state == "connected" {
            snapshot.last_connected_at_ms = Some(now_milliseconds());
            snapshot.last_error = None;
        } else {
            snapshot.last_error = last_error;
        }
    }

    pub fn set_available_update(&self, update: Option<DaemonRelease>) {
        self.snapshot
            .lock()
            .expect("daemon status lock poisoned")
            .available_update = update;
    }

    pub fn set_update_state(&self, update_state: &str, update_error: Option<String>) {
        let mut snapshot = self.snapshot.lock().expect("daemon status lock poisoned");
        snapshot.update_state = update_state.to_string();
        snapshot.update_error = update_error;
    }

    pub fn set_active_task_count(&self, active_task_count: usize) {
        self.snapshot
            .lock()
            .expect("daemon status lock poisoned")
            .active_task_count = active_task_count;
    }
}

pub fn now_milliseconds() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or_default()
}
