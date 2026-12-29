use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

use crate::agent_runtime::{
    AgentRuntime, RuntimeEvent, RuntimeEventSink, RuntimeRequest, RuntimeSession, RuntimeStartError,
};

pub struct EchoAgentRuntime;

impl AgentRuntime for EchoAgentRuntime {
    fn start(
        &self,
        request: RuntimeRequest,
        sink: RuntimeEventSink,
    ) -> Result<RuntimeSession, RuntimeStartError> {
        let stop_requested = Arc::new(AtomicBool::new(false));
        let runtime_stop_requested = Arc::clone(&stop_requested);
        thread::spawn(move || {
            sink(RuntimeEvent::Started {
                provider: "echo".to_string(),
                tool_count: 0,
            });
            for _ in 0..10 {
                if runtime_stop_requested.load(Ordering::SeqCst) {
                    sink(RuntimeEvent::Stopped);
                    return;
                }
                thread::sleep(Duration::from_millis(10));
            }
            sink(RuntimeEvent::Output {
                text: format!("Echo: {}", request.goal),
            });
            sink(RuntimeEvent::Step { tool_count: 0 });
            sink(RuntimeEvent::Completed {
                summary: "Echo completed".to_string(),
            });
        });
        Ok(RuntimeSession::new(stop_requested))
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    #[test]
    fn echo_runtime_emits_lifecycle_events() {
        let events = Arc::new(Mutex::new(Vec::new()));
        let captured = Arc::clone(&events);
        let runtime = EchoAgentRuntime;
        runtime
            .start(
                RuntimeRequest {
                    task_id: agent_please_daemon_protocol::TaskId::new(),
                    goal: "hello".to_string(),
                },
                Arc::new(move |event: RuntimeEvent| {
                    captured.lock().unwrap().push(event);
                }),
            )
            .unwrap();
        std::thread::sleep(Duration::from_millis(200));

        let events = events.lock().unwrap();
        assert_eq!(
            events.first(),
            Some(&RuntimeEvent::Started {
                provider: "echo".to_string(),
                tool_count: 0,
            })
        );
        assert!(events.contains(&RuntimeEvent::Output {
            text: "Echo: hello".to_string()
        }));
        assert_eq!(
            events.last(),
            Some(&RuntimeEvent::Completed {
                summary: "Echo completed".to_string()
            })
        );
    }
}
