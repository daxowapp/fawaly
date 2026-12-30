//! Asks the user's own Codex about its settings, and changes them through it, so an edit
//! stays confined to one value.

use crate::client_link::SERVER_NAME;
use crate::{Error, Result};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

pub struct CodexSettings {
    pub executable: PathBuf,
    pub home: PathBuf,
    pub directory: PathBuf,
    pub environment: Vec<(String, String)>,
}

impl CodexSettings {
    pub fn set_team_timeout(&self) -> Result<()> {
        let file = self.home.join(".codex").join("config.toml");
        let value = json!({"keyPath": format!("mcp_servers.{SERVER_NAME}.tool_timeout_sec"), "value": 3610, "mergeStrategy": "replace", "filePath": file.to_string_lossy()});
        self.request("config/value/write", value, "Codex could not save the team's task duration. Please retry setup.").map(|_| ())
    }

    /// Codex runs a new hook only once the user has approved it there. None when this
    /// version cannot say.
    pub fn approves_hooks(&self, ours: &dyn Fn(&str) -> bool) -> Option<bool> {
        let result = self.request("hooks/list", json!({"cwds": [self.home.to_string_lossy()]}), "Codex could not list its hooks.").ok()?;
        approved(&result, ours)
    }

    fn request(&self, method: &str, params: Value, failure: &str) -> Result<Value> {
        let failed = || Error::invalid(failure);
        let mut command = Command::new(&self.executable);
        command
            .arg("app-server")
            .env_clear()
            .envs(self.environment.iter().map(|(key, value)| (key, value)))
            .current_dir(&self.directory)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            command.creation_flags(0x0800_0000);
        }
        let mut child = command.spawn().map_err(|_| failed())?;
        let mut stdin = child.stdin.take().ok_or_else(failed)?;
        let stdout = child.stdout.take().ok_or_else(failed)?;
        let (sender, receiver) = mpsc::channel::<Value>();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines().map_while(std::result::Result::ok) {
                if let Ok(value) = serde_json::from_str::<Value>(&line) {
                    if sender.send(value).is_err() {
                        return;
                    }
                }
            }
        });
        let outcome = (|| -> Result<Value> {
            let mut send = |value: Value| writeln!(stdin, "{value}").map_err(|_| failed());
            let wait = |id: i64| -> Result<Value> {
                let deadline = Instant::now() + Duration::from_secs(15);
                loop {
                    let remaining = deadline.checked_duration_since(Instant::now()).ok_or_else(failed)?;
                    let mut message = receiver.recv_timeout(remaining).map_err(|_| failed())?;
                    if message.get("id") == Some(&json!(id)) {
                        return if message.get("error").is_none() { message.get_mut("result").map(Value::take).ok_or_else(failed) } else { Err(failed()) };
                    }
                }
            };
            send(json!({"id":1,"method":"initialize","params":{"clientInfo":{"name":"fawaly-setup","version":crate::VERSION},"capabilities":{}}}))?;
            wait(1)?;
            send(json!({"method":"initialized"}))?;
            send(json!({"id":2,"method":method,"params":params}))?;
            wait(2)
        })();
        let _ = child.kill();
        let _ = child.wait();
        outcome
    }
}

fn approved(result: &Value, ours: &dyn Fn(&str) -> bool) -> Option<bool> {
    let hooks: Vec<&Value> = result
        .get("data")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|folder| folder.get("hooks").and_then(Value::as_array))
        .flatten()
        .filter(|hook| hook.get("command").and_then(Value::as_str).is_some_and(ours))
        .collect();
    if hooks.is_empty() {
        return None;
    }
    Some(hooks.iter().all(|hook| hook.get("enabled") != Some(&json!(false)) && matches!(hook.get("trustStatus").and_then(Value::as_str), Some("trusted" | "managed"))))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_this_apps_hooks_need_the_users_approval() {
        let list = |status: &str, command: &str| json!({"data": [{"hooks": [{"command": "else", "trustStatus": "untrusted"}, {"command": command, "enabled": true, "trustStatus": status}]}]});
        let ours = |command: &str| command == "ours";
        assert_eq!(approved(&list("trusted", "ours"), &ours), Some(true));
        assert_eq!(approved(&list("untrusted", "ours"), &ours), Some(false));
        assert_eq!(approved(&list("trusted", "theirs"), &ours), None);
        assert_eq!(approved(&json!({}), &ours), None);
    }
}
