//! The team's MCP server in the settings of a program that has no command for adding one.

use crate::client_link::SERVER_NAME;
use crate::engine::Engine;
use crate::model::Agent;
use crate::settings_text::{SettingsText, UserFile};
use crate::{Error, Result};
use serde_json::{json, Value};
use std::path::PathBuf;

/// A program's own folder for settings: under `.config`, or AppData on Windows.
pub fn config_dir(engine: &Engine, program: &str) -> PathBuf {
    if cfg!(windows) {
        engine.home.join("AppData").join("Roaming").join(program)
    } else {
        engine.home.join(".config").join(program.to_lowercase())
    }
}

/// How the user finds a file: from their home folder, in their system's own spelling.
pub fn shown(engine: &Engine, path: &std::path::Path) -> String {
    match path.strip_prefix(&engine.home) {
        Ok(rest) => PathBuf::from("~").join(rest).display().to_string(),
        Err(_) => path.display().to_string(),
    }
}

pub struct ServerFile {
    file: UserFile,
    /// The key all servers are under.
    section: &'static str,
    /// What this program needs beyond the command and its arguments.
    extra: Value,
}

impl ServerFile {
    /// None for programs that add it through their own command, or by the user's hand.
    pub fn of(client: Agent, engine: &Engine) -> Option<Self> {
        // A tool call ends after a few minutes in most programs unless told otherwise, and a
        // worker's task may take an hour. The engine has a time limit of its own.
        let (path, extra) = match client {
            Agent::Gemini => (engine.home.join(".gemini").join("config").join("mcp_config.json"), json!({"timeoutSeconds": -1})),
            Agent::Cursor => (engine.home.join(".cursor").join("mcp.json"), json!({"type": "stdio"})),
            Agent::Copilot => (engine.home.join(".copilot").join("mcp-config.json"), json!({"type": "local", "tools": ["*"], "timeout": 3_610_000})),
            Agent::Devin => (config_dir(engine, "devin").join("mcp_config.json"), json!({})),
            Agent::Zed => (config_dir(engine, "Zed").join("settings.json"), json!({"timeout": 600})),
            _ => return None,
        };
        let unreadable = format!("{}'s settings could not be read, so they were left as they are. Fix {} and retry.", client.label(), shown(engine, &path));
        Some(Self { file: UserFile::new(path, unreadable), section: if client == Agent::Zed { "context_servers" } else { "mcpServers" }, extra })
    }

    fn unreadable(&self) -> Error {
        self.file.unreadable()
    }

    pub fn server(&self) -> Result<Option<Value>> {
        let settings = SettingsText::new(&self.file.text()?).object().ok_or_else(|| self.unreadable())?;
        Ok(settings.get(self.section).and_then(|servers| servers.get(SERVER_NAME)).cloned())
    }

    pub fn register(&self, command: &str, arguments: &[String]) -> Result<()> {
        let mut server = json!({"command": command, "args": arguments});
        if let (Some(server), Some(extra)) = (server.as_object_mut(), self.extra.as_object()) {
            server.extend(extra.clone());
        }
        self.save(Some(&server))
    }

    pub fn unregister(&self) -> Result<()> {
        if self.server()?.is_some() { self.save(None) } else { Ok(()) }
    }

    fn save(&self, server: Option<&Value>) -> Result<()> {
        let mut text = SettingsText::new(&self.file.text()?);
        if !text.set(self.section, SERVER_NAME, server) {
            return Err(self.unreadable());
        }
        self.file.write_text(&text.text())
    }
}
