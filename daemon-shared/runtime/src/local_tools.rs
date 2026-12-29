use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::Duration;

use serde_json::{Value, json};
use wait_timeout::ChildExt;

use crate::owned_runtime::ToolExecutor;
use crate::providers::{AgentTool, AgentToolCall, AgentToolResult, ToolContent};

pub struct LocalToolExecutor {
    shell_program: String,
    shell_argument: String,
}

impl LocalToolExecutor {
    pub fn new(shell_program: String, shell_argument: String) -> Self {
        Self {
            shell_program,
            shell_argument,
        }
    }

    fn run_command(&self, call: &AgentToolCall) -> AgentToolResult {
        let command = call
            .arguments
            .get("command")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if command.trim().is_empty() {
            return error_result(call, "The command is required.");
        }
        let working_directory = call
            .arguments
            .get("cwd")
            .and_then(Value::as_str)
            .map(PathBuf::from);
        let timeout_seconds = call
            .arguments
            .get("timeout_seconds")
            .and_then(Value::as_u64)
            .unwrap_or(120)
            .clamp(1, 3600);
        let mut process = Command::new(&self.shell_program);
        process
            .arg(&self.shell_argument)
            .arg(command)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if let Some(working_directory) = working_directory {
            process.current_dir(working_directory);
        }
        let mut child = match process.spawn() {
            Ok(child) => child,
            Err(error) => {
                return error_result(call, &format!("Couldn't start the command: {error}"));
            }
        };
        let timeout = Duration::from_secs(timeout_seconds);
        match child.wait_timeout(timeout) {
            Ok(Some(status)) => match child.wait_with_output() {
                Ok(output) => {
                    let stdout = String::from_utf8_lossy(&output.stdout);
                    let stderr = String::from_utf8_lossy(&output.stderr);
                    let mut text = String::new();
                    if !stdout.is_empty() {
                        text.push_str(&stdout);
                    }
                    if !stderr.is_empty() {
                        if !text.is_empty() {
                            text.push('\n');
                        }
                        text.push_str(&stderr);
                    }
                    if text.is_empty() {
                        text = format!("Command exited with {status}.");
                    }
                    AgentToolResult {
                        call_id: call.id.clone(),
                        name: call.name.clone(),
                        content: vec![ToolContent::Text(text)],
                        is_error: !status.success(),
                    }
                }
                Err(error) => {
                    error_result(call, &format!("Couldn't read the command output: {error}"))
                }
            },
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                error_result(
                    call,
                    &format!("The command exceeded {timeout_seconds} seconds and was stopped."),
                )
            }
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                error_result(call, &format!("Couldn't wait for the command: {error}"))
            }
        }
    }

    fn read_file(&self, call: &AgentToolCall) -> AgentToolResult {
        let path = match call.arguments.get("path").and_then(Value::as_str) {
            Some(path) if !path.is_empty() => path,
            _ => return error_result(call, "The file path is required."),
        };
        match std::fs::read_to_string(path) {
            Ok(contents) => text_result(call, contents),
            Err(error) => error_result(call, &format!("Couldn't read {path}: {error}")),
        }
    }

    fn write_file(&self, call: &AgentToolCall) -> AgentToolResult {
        let path = match call.arguments.get("path").and_then(Value::as_str) {
            Some(path) if !path.is_empty() => path,
            _ => return error_result(call, "The file path is required."),
        };
        let contents = call
            .arguments
            .get("content")
            .and_then(Value::as_str)
            .unwrap_or_default();
        match std::fs::write(path, contents) {
            Ok(()) => text_result(call, format!("Wrote {path}.")),
            Err(error) => error_result(call, &format!("Couldn't write {path}: {error}")),
        }
    }

    fn list_directory(&self, call: &AgentToolCall) -> AgentToolResult {
        let path = call
            .arguments
            .get("path")
            .and_then(Value::as_str)
            .unwrap_or(".");
        match std::fs::read_dir(path) {
            Ok(entries) => {
                let mut names = entries
                    .filter_map(|entry| entry.ok())
                    .map(|entry| entry.file_name().to_string_lossy().to_string())
                    .collect::<Vec<_>>();
                names.sort();
                text_result(call, names.join("\n"))
            }
            Err(error) => error_result(call, &format!("Couldn't list {path}: {error}")),
        }
    }
}

impl ToolExecutor for LocalToolExecutor {
    fn tools(&self) -> Vec<AgentTool> {
        vec![
            AgentTool {
                name: "run_command".to_string(),
                description: "Run a shell command with the current user's permissions.".to_string(),
                input_schema: json!({
                    "type": "object",
                    "required": ["command"],
                    "properties": {
                        "command": { "type": "string" },
                        "cwd": { "type": "string" },
                        "timeout_seconds": { "type": "integer", "minimum": 1, "maximum": 3600 }
                    }
                }),
            },
            AgentTool {
                name: "read_file".to_string(),
                description: "Read a UTF-8 text file from the local filesystem.".to_string(),
                input_schema: json!({
                    "type": "object",
                    "required": ["path"],
                    "properties": { "path": { "type": "string" } }
                }),
            },
            AgentTool {
                name: "write_file".to_string(),
                description: "Write a UTF-8 text file to the local filesystem.".to_string(),
                input_schema: json!({
                    "type": "object",
                    "required": ["path", "content"],
                    "properties": {
                        "path": { "type": "string" },
                        "content": { "type": "string" }
                    }
                }),
            },
            AgentTool {
                name: "list_directory".to_string(),
                description: "List entries in a local directory.".to_string(),
                input_schema: json!({
                    "type": "object",
                    "properties": { "path": { "type": "string" } }
                }),
            },
        ]
    }

    fn execute(&self, call: &AgentToolCall) -> AgentToolResult {
        match call.name.as_str() {
            "run_command" => self.run_command(call),
            "read_file" => self.read_file(call),
            "write_file" => self.write_file(call),
            "list_directory" => self.list_directory(call),
            _ => error_result(call, &format!("Unknown tool: {}", call.name)),
        }
    }
}

fn text_result(call: &AgentToolCall, text: String) -> AgentToolResult {
    AgentToolResult {
        call_id: call.id.clone(),
        name: call.name.clone(),
        content: vec![ToolContent::Text(text)],
        is_error: false,
    }
}

fn error_result(call: &AgentToolCall, message: &str) -> AgentToolResult {
    AgentToolResult {
        call_id: call.id.clone(),
        name: call.name.clone(),
        content: vec![ToolContent::Text(message.to_string())],
        is_error: true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn executor() -> LocalToolExecutor {
        if cfg!(windows) {
            LocalToolExecutor::new("cmd".to_string(), "/C".to_string())
        } else {
            LocalToolExecutor::new("sh".to_string(), "-c".to_string())
        }
    }

    #[test]
    fn local_tools_execute_shell_and_file_operations() {
        let directory = tempfile::tempdir().unwrap();
        let file_path = directory.path().join("note.txt");
        let executor = executor();
        let write = executor.execute(&AgentToolCall {
            id: "call-1".to_string(),
            name: "write_file".to_string(),
            arguments: json!({
                "path": file_path,
                "content": "hello from tools"
            }),
            thought_signature: None,
        });
        assert!(!write.is_error);

        let read = executor.execute(&AgentToolCall {
            id: "call-2".to_string(),
            name: "read_file".to_string(),
            arguments: json!({ "path": file_path }),
            thought_signature: None,
        });
        assert!(!read.is_error);
        assert!(format!("{:?}", read.content).contains("hello from tools"));

        let shell = executor.execute(&AgentToolCall {
            id: "call-3".to_string(),
            name: "run_command".to_string(),
            arguments: json!({ "command": "printf daemon-tool" }),
            thought_signature: None,
        });
        assert!(!shell.is_error);
        assert!(format!("{:?}", shell.content).contains("daemon-tool"));
    }
}
