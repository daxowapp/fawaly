use crate::codex_settings::CodexSettings;
use crate::engine::{same_path, Engine};
use crate::hook_file::HookFile;
use crate::installer::retry_while_denied;
use crate::model::Agent;
use crate::process::{self, LoginCommand, LoginReply};
use crate::server_file::{config_dir, ServerFile};
use crate::settings_text::UserFile;
use crate::{gemini, paths, Error, Result};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Duration;

pub const SERVER_NAME: &str = "fawaly_team";
pub const ENGINE_NAME: &str = "sudo-interns-engine";
/// Marks the data folder so the launcher can locate it from its own path.
pub const ROOT_MARKER: &str = ".sudo-interns-root";

pub type Execute = Arc<dyn Fn(&LoginCommand, Duration) -> Result<LoginReply> + Send + Sync>;

#[derive(Debug, PartialEq, Eq)]
pub struct Entry {
    pub command: String,
    pub arguments: Vec<String>,
    pub environment: bool,
    /// Turned off in the primary's own settings.
    pub disabled: bool,
}

/// What the primary's own settings say about this team.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LinkState {
    Connected,
    Missing,
    ConnectedElsewhere,
    Unreadable,
}

/// Whether the user can give this primary work.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Access {
    Ready,
    SignedOut,
    Missing,
}

pub struct ClientLink {
    pub engine: Engine,
    pub execute: Execute,
    /// Off in tests, where Codex is not a real program.
    pub ask_codex: bool,
}

/// A stable copy: package install paths and AppImage mounts change between runs.
pub fn launcher_path(engine: &Engine) -> PathBuf {
    engine.root.join("bin").join(paths::exe_name(ENGINE_NAME))
}

fn file_digest(path: &Path) -> Option<String> {
    std::fs::read(path).ok().map(|data| hex::encode(Sha256::digest(data)))
}

/// Copies the engine into place. A running copy on Windows is moved aside first.
pub fn prepare_launcher(engine: &Engine, source: &Path) -> Result<PathBuf> {
    let target = launcher_path(engine);
    let folder = target.parent().ok_or_else(|| Error::invalid("Invalid launcher folder."))?.to_path_buf();
    paths::ensure_private_dir(&folder)?;
    std::fs::write(engine.root.join(ROOT_MARKER), b"")?;
    if let Ok(entries) = std::fs::read_dir(&folder) {
        for entry in entries.flatten() {
            if entry.file_name().to_string_lossy().starts_with(".old-") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    if !source.is_file() {
        return Err(Error::invalid("The team engine is missing from this installation. Reinstall Sudo Interns."));
    }
    if file_digest(source) == file_digest(&target) && target.is_file() {
        return Ok(target);
    }
    install_launcher(source, &target, cfg!(windows), |from, to| std::fs::rename(from, to), Duration::from_millis(250))?;
    Ok(target)
}

/// Takes the launcher away when the app is uninstalled, so that long work ends after the
/// parts under way instead of going on without an app. The next version of the app puts it
/// back, and the work continues. A running executable can be renamed on Windows, not deleted.
pub fn retire_launcher(engine: &Engine) {
    let target = launcher_path(engine);
    let parked = target.with_file_name(format!(".old-{}", uuid::Uuid::new_v4()));
    if std::fs::rename(&target, &parked).is_ok() {
        let _ = std::fs::remove_file(parked);
    }
}

/// The old launcher is deleted only once the new one is in place.
fn swap_launcher(temporary: &Path, target: &Path, parked: &Path, rename: &impl Fn(&Path, &Path) -> std::io::Result<()>, pause: Duration) -> std::io::Result<()> {
    retry_while_denied(|| rename(target, parked), pause)?;
    if let Err(error) = retry_while_denied(|| rename(temporary, target), pause) {
        let _ = retry_while_denied(|| rename(parked, target), pause);
        return Err(error);
    }
    let _ = std::fs::remove_file(parked);
    Ok(())
}

/// `park_first` is for Windows, where a running executable cannot be overwritten.
/// Elsewhere one rename replaces the launcher, so it is never missing.
fn install_launcher(source: &Path, target: &Path, park_first: bool, rename: impl Fn(&Path, &Path) -> std::io::Result<()>, pause: Duration) -> Result<()> {
    let folder = target.parent().ok_or_else(|| Error::invalid("Invalid launcher folder."))?;
    let temporary = folder.join(format!(".new-{}", uuid::Uuid::new_v4()));
    let installed = (|| -> Result<()> {
        std::fs::copy(source, &temporary)?;
        paths::set_executable(&temporary)?;
        if park_first && target.exists() {
            let parked = folder.join(format!(".old-{}", uuid::Uuid::new_v4()));
            swap_launcher(&temporary, target, &parked, &rename, pause)?;
        } else {
            retry_while_denied(|| rename(&temporary, target), pause)?;
        }
        Ok(())
    })();
    if installed.is_err() {
        let _ = retry_while_denied(|| std::fs::remove_file(&temporary), pause);
    }
    installed
}

/// A registration this app wrote earlier, whose program has since been deleted.
/// It can never start, so replacing it takes nothing away from the user.
fn is_dead_copy(entry: &Entry, expected: &[String]) -> bool {
    let program = Path::new(&entry.command);
    let named = program.file_stem().is_some_and(|name| name == ENGINE_NAME || name == "fawaly-team");
    named && program.is_absolute() && entry.arguments == expected && !entry.environment && matches!(program.try_exists(), Ok(false))
}

fn expected_arguments(primary: Agent) -> Vec<String> {
    vec!["mcp".to_string(), "--client".to_string(), primary.raw().to_string()]
}

impl ClientLink {
    pub fn new(engine: Engine) -> Self {
        let never = Arc::new(AtomicBool::new(false));
        Self {
            engine,
            execute: Arc::new(move |command, timeout| process::run_login(command, timeout, &never, &|_| {})),
            ask_codex: true,
        }
    }

    fn environment(&self) -> Vec<(String, String)> {
        let mut values = process::base_environment(&self.engine.home);
        values.push(("CODEX_HOME".into(), self.engine.home.join(".codex").to_string_lossy().to_string()));
        values.extend(gemini::environment());
        values
    }

    fn command(&self, executable: &Path, arguments: Vec<String>) -> LoginCommand {
        LoginCommand { executable: executable.to_path_buf(), arguments, environment: self.environment(), directory: self.engine.root.clone(), input: None, finished: None }
    }

    fn remove_arguments(primary: Agent) -> Vec<String> {
        let values: &[&str] = if primary == Agent::Codex { &["mcp", "remove", SERVER_NAME] } else { &["mcp", "remove", "--scope", "user", SERVER_NAME] };
        values.iter().map(ToString::to_string).collect()
    }

    /// Where the installers of its publisher put a program, and what using it leaves behind.
    fn traces(&self, primary: Agent) -> Vec<PathBuf> {
        let home = &self.engine.home;
        let (local, roaming) = (home.join("AppData/Local"), home.join("AppData/Roaming"));
        let mut traces: Vec<PathBuf> = match primary {
            Agent::Codex => vec![home.join(".codex/sessions"), local.join("Programs/Codex"), roaming.join("npm/codex.cmd")],
            Agent::Claude => vec![home.join(".claude/projects"), local.join("AnthropicClaude"), roaming.join("npm/claude.cmd")],
            Agent::Gemini => vec![home.join(".gemini/antigravity-cli/brain"), local.join("Programs/Antigravity")],
            _ => Vec::new(),
        };
        let (programs, settings, commands): (&[&str], &[&str], &[&str]) = match primary {
            Agent::Cursor => (&["cursor"], &["Cursor"], &["cursor", "cursor-agent"]),
            Agent::Copilot => (&["Microsoft VS Code", "Microsoft VS Code Insiders"], &["Code", "Code - Insiders"], &["code", "code-insiders", "copilot"]),
            Agent::Devin => (&["Devin Desktop", "Devin", "Windsurf"], &["Devin", "Windsurf", "devin"], &["devin", "windsurf"]),
            Agent::Zed => (&["Zed", "Zed Preview"], &["Zed", "zed"], &["zed", "zeditor"]),
            _ => (&[], &[], &[]),
        };
        if cfg!(windows) {
            traces.extend(programs.iter().map(|name| local.join("Programs").join(name)));
            traces.extend(programs.iter().filter_map(|name| Some(PathBuf::from(std::env::var_os("ProgramFiles")?).join(name))));
            traces.extend(settings.iter().map(|name| roaming.join(name)));
        } else {
            traces.extend(settings.iter().map(|name| home.join(".config").join(name)));
            let folders = [home.join(".local/bin"), "/usr/local/bin".into(), "/usr/bin".into(), "/snap/bin".into()];
            traces.extend(folders.iter().flat_map(|folder| commands.iter().map(move |name| folder.join(name))));
        }
        traces
    }

    /// The user's own command, a desktop app, a package manager's copy, or past sessions.
    pub fn is_present(&self, primary: Agent) -> bool {
        // Nobody but the user knows where that one is.
        primary == Agent::Other || self.engine.own_executable(primary).is_some() || self.traces(primary).iter().any(|path| path.exists())
    }

    /// Only a clear answer from the user's own command counts as signed out.
    pub fn access(&self, primary: Agent) -> Access {
        let own = if primary.is_lead_only() { None } else { self.engine.own_executable(primary) };
        let Some(executable) = own else {
            return if self.is_present(primary) { Access::Ready } else { Access::Missing };
        };
        let arguments: &[&str] = match primary {
            Agent::Codex => &["login", "status"],
            Agent::Gemini => &["login", "--status"],
            _ => &["auth", "status", "--json"],
        };
        let command = self.command(&executable, arguments.iter().map(ToString::to_string).collect());
        let Ok(reply) = (self.execute)(&command, Duration::from_secs(20)) else { return Access::Ready };
        let said = format!("{}{}", reply.output, reply.error_output).to_lowercase();
        let signed_out = match primary {
            Agent::Codex => said.contains("not logged in"),
            Agent::Gemini => reply.exit_code != 0 && said.contains("not signed in"),
            _ => serde_json::from_str::<Value>(&reply.output).is_ok_and(|answer| answer.get("loggedIn").and_then(Value::as_bool) == Some(false)),
        };
        if signed_out { Access::SignedOut } else { Access::Ready }
    }

    /// Signs the user's own command in through the browser, as its login command does in a terminal.
    pub fn sign_in(&self, primary: Agent, cancel: &AtomicBool, on_url: process::UrlCallback<'_>) -> Result<()> {
        let executable = self.engine.own_executable(primary).ok_or_else(|| Error::invalid("Prepare your primary agent first."))?;
        let arguments: &[&str] = if primary == Agent::Claude { &["auth", "login", "--claudeai"] } else { &["login"] };
        let command = self.command(&executable, arguments.iter().map(ToString::to_string).collect());
        let reply = process::run_login(&command, Duration::from_secs(600), cancel, on_url)?;
        if reply.exit_code != 0 || self.access(primary) != Access::Ready {
            return Err(Error::invalid("Sign-in was not completed. You can retry from this screen."));
        }
        Ok(())
    }

    /// The command its settings are read and changed with. The settings of the editors are
    /// a file, so those need none.
    fn program(&self, primary: Agent) -> Option<PathBuf> {
        if primary.is_lead_only() { Some(PathBuf::new()) } else { self.engine.executable(primary) }
    }

    pub fn entry(&self, primary: Agent) -> Result<Option<Entry>> {
        let value: Option<Value> = if primary == Agent::Codex {
            let executable = self.program(primary).ok_or_else(|| Error::invalid("Prepare your primary agent first."))?;
            let arguments = ["mcp", "get", SERVER_NAME, "--json"].map(str::to_string).to_vec();
            let reply = (self.execute)(&self.command(&executable, arguments), Duration::from_secs(15))?;
            if reply.exit_code != 0 {
                if format!("{}{}", reply.output, reply.error_output).contains("No MCP server named") {
                    return Ok(None);
                }
                return Err(Error::invalid("Codex settings could not be read. Check your agent's settings and retry."));
            }
            let value = serde_json::from_str::<Value>(&reply.output)?;
            value.get("transport").cloned()
        } else if let Some(file) = ServerFile::of(primary, &self.engine) {
            file.server()?
        } else {
            match std::fs::read(self.engine.home.join(".claude.json")) {
                Ok(data) => serde_json::from_slice::<Value>(&data)?.get("mcpServers").and_then(|servers| servers.get(SERVER_NAME)).cloned(),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
                Err(error) => return Err(error.into()),
            }
        };
        Ok(value.map(|value| Entry {
            command: value.get("command").and_then(Value::as_str).unwrap_or("").to_string(),
            arguments: value.get("args").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).map(str::to_string).collect(),
            environment: value.get("env").and_then(Value::as_object).is_some_and(|env| !env.is_empty()),
            disabled: value.get("disabled").and_then(Value::as_bool).unwrap_or(value.get("enabled").and_then(Value::as_bool) == Some(false)),
        }))
    }

    /// Changes nothing.
    pub fn state(&self, primary: Agent) -> LinkState {
        if primary == Agent::Other {
            return if ClientSeen::load(&self.engine, primary).is_some() { LinkState::Connected } else { LinkState::Missing };
        }
        if self.program(primary).is_none() {
            return LinkState::Missing;
        }
        let expected = expected_arguments(primary);
        match self.entry(primary) {
            Err(_) => LinkState::Unreadable,
            Ok(None) => LinkState::Missing,
            Ok(Some(entry)) if same_path(Path::new(&entry.command), &launcher_path(&self.engine)) && entry.arguments == expected => {
                if entry.disabled { LinkState::Missing } else { LinkState::Connected }
            }
            // `connect` replaces a dead registration of this app and refuses any other.
            Ok(Some(entry)) if is_dead_copy(&entry, &expected) => LinkState::Missing,
            Ok(Some(_)) => LinkState::ConnectedElsewhere,
        }
    }

    /// Only our own registration is touched. Other MCP servers stay as they are.
    pub fn connect(&self, primary: Agent, engine_source: &Path) -> Result<()> {
        let executable = self.program(primary).filter(|_| primary.is_primary()).ok_or_else(|| Error::invalid("Prepare your primary agent first."))?;
        paths::ensure_private_dir(&self.engine.root)?;
        let launcher = launcher_path(&self.engine);
        let launcher_text = launcher.to_string_lossy().to_string();
        let expected = expected_arguments(primary);
        // The user adds it to a program of their own. The guide shows them what to add.
        if primary == Agent::Other {
            prepare_launcher(&self.engine, engine_source)?;
            return self.check_engine(primary);
        }
        let file = ServerFile::of(primary, &self.engine);
        let mut saved = self.entry(primary)?;
        if let Some(existing) = &saved {
            if is_dead_copy(existing, &expected) {
                if file.is_none() {
                    let reply = (self.execute)(&self.command(&executable, Self::remove_arguments(primary)), Duration::from_secs(30))?;
                    if reply.exit_code != 0 {
                        return Err(Error::invalid("An old team connection could not be removed. Please retry."));
                    }
                }
                saved = None;
            } else if !same_path(Path::new(&existing.command), &launcher) || existing.arguments != expected || existing.environment {
                return Err(Error::invalid("A different Sudo Interns team connection already exists. Open your agent's MCP settings to review it before reconnecting."));
            }
        }
        prepare_launcher(&self.engine, engine_source)?;
        if let Some(file) = file {
            if saved.is_none_or(|entry| entry.disabled) {
                file.register(&launcher_text, &expected)?;
            }
        } else if saved.is_none() {
            let mut arguments: Vec<String> = if primary == Agent::Codex {
                vec!["mcp".to_string(), "add".to_string(), SERVER_NAME.to_string(), "--".to_string(), launcher_text.clone()]
            } else {
                ["mcp", "add", "--scope", "user", "--transport", "stdio", SERVER_NAME, "--", launcher_text.as_str()].map(str::to_string).to_vec()
            };
            arguments.extend(expected.clone());
            let reply = (self.execute)(&self.command(&executable, arguments), Duration::from_secs(30))?;
            if reply.exit_code != 0 {
                return Err(Error::invalid("The team connection could not be saved in your primary agent. Please retry."));
            }
        }
        if self.state(primary) != LinkState::Connected {
            return Err(Error::invalid("The primary agent has not confirmed its team settings. Please retry."));
        }
        if primary == Agent::Codex && self.ask_codex {
            self.codex(executable).set_team_timeout()?;
        }
        self.check_engine(primary)?;
        // The team works without this. The health check reports it if it is missing.
        let _ = self.install_rules(primary);
        Ok(())
    }

    fn codex(&self, executable: PathBuf) -> CodexSettings {
        CodexSettings { executable, home: self.engine.home.clone(), directory: self.engine.root.clone(), environment: self.environment() }
    }

    /// The hooks and instructions that hold the primary to the team.
    pub fn install_rules(&self, primary: Agent) -> Result<()> {
        if let Some(hooks) = HookFile::of(primary, &self.engine) {
            hooks.install()?;
        }
        if let Some(block) = InstructionBlock::of(primary, &self.engine) {
            block.install()?;
        }
        Ok(())
    }

    /// Whether the primary's own hooks hold it to the team.
    pub fn enforces(&self, primary: Agent) -> bool {
        HookFile::of(primary, &self.engine).is_some_and(|hooks| hooks.installed())
    }

    /// Whether the hooks are in place but do nothing until the user approves them there.
    pub fn awaits_approval(&self, primary: Agent) -> bool {
        if primary != Agent::Codex || !self.ask_codex {
            return false;
        }
        let (Some(executable), Some(hooks)) = (self.program(primary), HookFile::of(primary, &self.engine)) else { return false };
        self.codex(executable).approves_hooks(&|command| hooks.names_ours(command)) == Some(false)
    }

    pub fn remove_rules(&self, primary: Agent) -> Result<()> {
        if let Some(hooks) = HookFile::of(primary, &self.engine) {
            hooks.remove()?;
        }
        if let Some(block) = InstructionBlock::of(primary, &self.engine) {
            block.remove()?;
        }
        Ok(())
    }

    /// Undoes `connect`, and leaves a connection that is not this app's alone.
    pub fn disconnect(&self, primary: Agent) -> Result<bool> {
        self.remove_rules(primary)?;
        if primary == Agent::Other {
            let known = ClientSeen::load(&self.engine, primary).is_some();
            ClientSeen::forget(&self.engine, primary);
            return Ok(known);
        }
        // Gemini's connection is only a file, so it goes even without its program.
        let executable = match self.program(primary) {
            Some(executable) => executable,
            None if primary == Agent::Gemini => PathBuf::new(),
            None => return Ok(false),
        };
        let Some(entry) = self.entry(primary)? else {
            return Ok(false);
        };
        if !same_path(Path::new(&entry.command), &launcher_path(&self.engine)) && !is_dead_copy(&entry, &expected_arguments(primary)) {
            return Err(Error::invalid("The saved connection points elsewhere, so it was left in place."));
        }
        if let Some(file) = ServerFile::of(primary, &self.engine) {
            file.unregister()?;
            return Ok(true);
        }
        let reply = (self.execute)(&self.command(&executable, Self::remove_arguments(primary)), Duration::from_secs(30))?;
        if reply.exit_code != 0 {
            return Err(Error::invalid("The team connection could not be removed. Please retry."));
        }
        Ok(true)
    }

    pub fn check_engine(&self, primary: Agent) -> Result<()> {
        let requests = [
            json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":SETUP_NAME,"version":crate::VERSION}}}),
            json!({"jsonrpc":"2.0","method":"notifications/initialized"}),
            json!({"jsonrpc":"2.0","id":2,"method":"tools/list"}),
        ];
        let input = requests.iter().map(Value::to_string).collect::<Vec<_>>().join("\n") + "\n";
        let mut command = self.command(&launcher_path(&self.engine), vec!["mcp".to_string(), "--client".to_string(), primary.raw().to_string()]);
        command.input = Some(input);
        let reply = (self.execute)(&command, Duration::from_secs(15))?;
        let listing = reply.output.lines().filter_map(|line| serde_json::from_str::<Value>(line).ok()).find(|value| value.get("id") == Some(&json!(2)));
        let names: Vec<String> = listing
            .as_ref()
            .and_then(|value| value.pointer("/result/tools"))
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|tool| tool.get("name").and_then(Value::as_str).map(str::to_string))
            .collect();
        if reply.exit_code == 0 && ["roster_get", "consult", "delegate"].iter().all(|name| names.iter().any(|value| value == name)) {
            Ok(())
        } else {
            Err(Error::invalid("The team connection was saved, but its engine check failed. Please retry."))
        }
    }
}

/// The program that last opened the team's connection as a given primary. For a program
/// this app does not know, it is the only sign that the user has added the connection.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClientSeen {
    pub name: String,
    pub at: DateTime<Utc>,
}

/// The app's own check opens the same connection and says nothing about the user's program.
pub const SETUP_NAME: &str = "fawaly-setup";

impl ClientSeen {
    fn file(engine: &Engine, primary: Agent) -> PathBuf {
        engine.root.join("clients").join(format!("{}.json", primary.raw()))
    }

    pub fn load(engine: &Engine, primary: Agent) -> Option<Self> {
        serde_json::from_slice(&std::fs::read(Self::file(engine, primary)).ok()?).ok()
    }

    pub fn forget(engine: &Engine, primary: Agent) {
        let _ = std::fs::remove_file(Self::file(engine, primary));
    }

    /// `info` is what the program says about itself when it opens the connection.
    pub fn note(engine: &Engine, primary: Agent, info: Option<&Value>) {
        let text = |key: &str| info.and_then(|info| info.get(key)).and_then(Value::as_str);
        if text("name") == Some(SETUP_NAME) {
            return;
        }
        let name = text("title").or(text("name")).unwrap_or_default().chars().take(60).collect();
        if let Ok(data) = serde_json::to_vec(&Self { name, at: Utc::now() }) {
            let _ = paths::write_atomic(&Self::file(engine, primary), &data);
        }
    }
}

/// What the user adds to a program this app does not know.
#[derive(Clone, Debug, Serialize)]
pub struct ToolGuide {
    /// The form most programs take.
    pub settings: String,
    /// For programs that ask for one command.
    pub command: String,
    pub instructions: &'static str,
}

const INSTRUCTIONS: &str = "## Fawaly team
The user set up a team of AI workers and wants it used. You reach it through the fawaly_team MCP tools.
- For any request that changes files or needs real investigation, call roster_get first, then hand the work out with delegate or delegate_batch before you edit anything yourself.
- When a result says it is running, call wait with its callId until it is finished.
- Then read the changed files, run checks and record a review.
- Answer questions and make one-line changes directly.
- If the fawaly_team tools are missing, tell the user to open Sudo Interns and check the connection.";

impl ToolGuide {
    pub fn new(engine: &Engine) -> Self {
        let launcher = launcher_path(engine).to_string_lossy().to_string();
        let arguments = expected_arguments(Agent::Other);
        let servers = json!({"mcpServers": {SERVER_NAME: {"command": launcher, "args": arguments}}});
        let quoted = if cfg!(windows) { format!("\"{launcher}\"") } else { format!("'{}'", launcher.replace('\'', "'\\''")) };
        Self { settings: serde_json::to_string_pretty(&servers).unwrap_or_default(), command: format!("{quoted} {}", arguments.join(" ")), instructions: INSTRUCTIONS }
    }
}

/// The team's instructions inside a file of the user's own, between two marks.
struct InstructionBlock {
    file: UserFile,
}

const BLOCK_START: &str = "<!-- fawaly-team:start -->";
const BLOCK_END: &str = "<!-- fawaly-team:end -->";

impl InstructionBlock {
    /// None for programs that get their instructions another way.
    fn of(primary: Agent, engine: &Engine) -> Option<Self> {
        (primary == Agent::Zed).then(|| Self { file: UserFile::new(config_dir(engine, "Zed").join("AGENTS.md"), "Zed's instructions could not be read, so they were left as they are.") })
    }

    fn install(&self) -> Result<()> {
        let others = self.without()?;
        let before = if others.is_empty() { String::new() } else { format!("{others}\n\n") };
        self.file.write_text(&format!("{before}{BLOCK_START}\n{INSTRUCTIONS}\n{BLOCK_END}\n"))
    }

    fn remove(&self) -> Result<()> {
        if !self.file.text()?.contains(BLOCK_START) {
            return Ok(());
        }
        let others = self.without()?;
        if others.is_empty() {
            std::fs::remove_file(&self.file.path)?;
            return Ok(());
        }
        self.file.write_text(&format!("{others}\n"))
    }

    fn without(&self) -> Result<String> {
        let text = self.file.text()?;
        let (Some(start), Some(end)) = (text.find(BLOCK_START), text.find(BLOCK_END)) else { return Ok(text.trim().to_string()) };
        if end < start {
            return Ok(text.trim().to_string());
        }
        Ok(format!("{}{}", &text[..start], &text[end + BLOCK_END.len()..]).trim().to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secrets::MemorySecrets;
    use std::sync::Mutex;

    struct Fixture {
        _root: tempfile::TempDir,
        link: ClientLink,
        calls: Arc<Mutex<Vec<Vec<String>>>>,
        source: PathBuf,
    }

    fn fixture(respond: impl Fn(&LoginCommand) -> LoginReply + Send + Sync + 'static) -> Fixture {
        let root = tempfile::tempdir().unwrap();
        let home = root.path().join("home");
        std::fs::create_dir_all(&home).unwrap();
        let engine = Engine::with(root.path().join("data"), home, Arc::new(MemorySecrets::default()));
        for agent in [Agent::Codex, Agent::Claude] {
            let runtime = engine.runtime_dir(agent);
            std::fs::create_dir_all(&runtime).unwrap();
            std::fs::write(runtime.join(paths::exe_name(agent.raw())), "x").unwrap();
        }
        let source = root.path().join("source-engine");
        std::fs::write(&source, "engine-v1").unwrap();
        let calls = Arc::new(Mutex::new(Vec::new()));
        let seen = calls.clone();
        let execute: Execute = Arc::new(move |command, _| {
            seen.lock().unwrap().push(command.arguments.clone());
            Ok(respond(command))
        });
        Fixture { _root: root, link: ClientLink { engine, execute, ask_codex: false }, calls, source }
    }

    fn tools_reply() -> LoginReply {
        LoginReply { exit_code: 0, output: "{\"id\":1}\n{\"id\":2,\"result\":{\"tools\":[{\"name\":\"roster_get\"},{\"name\":\"consult\"},{\"name\":\"delegate\"}]}}\n".into(), error_output: String::new() }
    }

    #[test]
    fn claude_registration_preserves_other_servers() {
        let shared: Arc<Mutex<Option<PathBuf>>> = Arc::new(Mutex::new(None));
        let observed = shared.clone();
        let fixture = fixture(move |command| {
            if command.arguments.first().map(String::as_str) == Some("mcp") && command.arguments.get(1).map(String::as_str) == Some("add") {
                // Stand-in for the official CLI, which merges into the user's file.
                let home = observed.lock().unwrap().clone().unwrap();
                let file = home.join(".claude.json");
                let mut settings: Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
                let separator = command.arguments.iter().position(|value| value == "--").unwrap();
                settings["mcpServers"][SERVER_NAME] = json!({"command": command.arguments[separator + 1], "args": command.arguments[separator + 2..]});
                std::fs::write(file, serde_json::to_vec(&settings).unwrap()).unwrap();
                return LoginReply::default();
            }
            tools_reply()
        });
        *shared.lock().unwrap() = Some(fixture.link.engine.home.clone());
        let file = fixture.link.engine.home.join(".claude.json");
        std::fs::write(&file, r#"{"mcpServers":{"other":{"command":"keep-me"}},"theme":"dark"}"#).unwrap();
        fixture.link.connect(Agent::Claude, &fixture.source).unwrap();
        let settings: Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
        assert_eq!(settings["mcpServers"]["other"]["command"], "keep-me");
        assert_eq!(settings["theme"], "dark");
        assert!(launcher_path(&fixture.link.engine).is_file());
        let calls = fixture.calls.lock().unwrap();
        assert!(calls.iter().any(|call| call.len() > 3 && call[..4] == ["mcp", "add", "--scope", "user"]));
    }

    #[test]
    fn a_foreign_registration_is_left_alone() {
        let fixture = fixture(|_| tools_reply());
        std::fs::write(fixture.link.engine.home.join(".claude.json"), format!(r#"{{"mcpServers":{{"{SERVER_NAME}":{{"command":"/somewhere/else","args":[]}}}}}}"#)).unwrap();
        assert!(fixture.link.connect(Agent::Claude, &fixture.source).unwrap_err().to_string().contains("different"));
        assert!(fixture.link.disconnect(Agent::Claude).is_err());
        assert!(fixture.calls.lock().unwrap().is_empty());
    }

    #[test]
    fn only_this_apps_own_dead_registration_is_replaced() {
        let folder = tempfile::tempdir().unwrap();
        let expected = ["mcp", "--client", "claude"].map(str::to_string).to_vec();
        let entry = |command: PathBuf| Entry { command: command.to_string_lossy().to_string(), arguments: expected.clone(), environment: false, disabled: false };
        let gone = folder.path().join("fawaly-team");
        assert!(is_dead_copy(&entry(gone.clone()), &expected));
        assert!(!is_dead_copy(&entry(folder.path().join("someone-else")), &expected));
        assert!(!is_dead_copy(&Entry { arguments: vec![], ..entry(gone.clone()) }, &expected));
        std::fs::write(&gone, "").unwrap();
        assert!(!is_dead_copy(&entry(gone), &expected), "a program that exists may be another copy of the app");
    }

    #[test]
    fn a_failed_engine_check_is_reported() {
        let fixture = fixture(|command| {
            if command.input.is_some() {
                LoginReply { exit_code: 1, ..Default::default() }
            } else {
                LoginReply::default()
            }
        });
        let launcher = launcher_path(&fixture.link.engine).to_string_lossy().to_string();
        let args = r#"["mcp","--client","claude"]"#;
        let body = format!(r#"{{"mcpServers":{{"{SERVER_NAME}":{{"command":{},"args":{args}}}}}}}"#, serde_json::to_string(&launcher).unwrap());
        std::fs::write(fixture.link.engine.home.join(".claude.json"), body).unwrap();
        assert!(fixture.link.connect(Agent::Claude, &fixture.source).unwrap_err().to_string().contains("engine check"));
    }

    #[test]
    fn launcher_updates_when_the_engine_changes() {
        let fixture = fixture(|_| tools_reply());
        let target = prepare_launcher(&fixture.link.engine, &fixture.source).unwrap();
        assert_eq!(std::fs::read_to_string(&target).unwrap(), "engine-v1");
        std::fs::write(&fixture.source, "engine-v2").unwrap();
        prepare_launcher(&fixture.link.engine, &fixture.source).unwrap();
        assert_eq!(std::fs::read_to_string(&target).unwrap(), "engine-v2");
    }

    #[test]
    fn uninstalling_takes_the_launcher_and_the_next_version_puts_it_back() {
        let fixture = fixture(|_| tools_reply());
        let launcher = prepare_launcher(&fixture.link.engine, &fixture.source).unwrap();
        retire_launcher(&fixture.link.engine);
        assert_eq!(std::fs::read_dir(launcher.parent().unwrap()).unwrap().count(), 0);
        retire_launcher(&fixture.link.engine);
        assert_eq!(prepare_launcher(&fixture.link.engine, &fixture.source).unwrap(), launcher);
        assert!(launcher.is_file());
    }

    fn launcher_folder() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let root = tempfile::tempdir().unwrap();
        let folder = root.path().join("bin");
        std::fs::create_dir_all(&folder).unwrap();
        let source = root.path().join("new-engine");
        std::fs::write(&source, "new").unwrap();
        let target = folder.join("engine");
        std::fs::write(&target, "old").unwrap();
        (root, source, target)
    }

    fn only_launcher_remains(target: &Path, contents: &str) {
        let names: Vec<String> = std::fs::read_dir(target.parent().unwrap()).unwrap().map(|entry| entry.unwrap().file_name().to_string_lossy().to_string()).collect();
        assert_eq!(names, ["engine"]);
        assert_eq!(std::fs::read_to_string(target).unwrap(), contents);
    }

    fn denied() -> std::io::Error {
        std::io::Error::from(std::io::ErrorKind::PermissionDenied)
    }

    fn is_new_copy(path: &Path) -> bool {
        path.file_name().unwrap().to_string_lossy().starts_with(".new-")
    }

    #[test]
    fn a_launcher_that_stays_locked_is_rolled_back() {
        let (_root, source, target) = launcher_folder();
        let outcome = install_launcher(&source, &target, true, |from, to| if is_new_copy(from) { Err(denied()) } else { std::fs::rename(from, to) }, Duration::ZERO);
        assert!(outcome.is_err());
        only_launcher_remains(&target, "old");
    }

    #[test]
    fn a_briefly_locked_launcher_is_retried_and_the_old_copy_removed() {
        let (_root, source, target) = launcher_folder();
        let refusals = std::cell::Cell::new(2);
        let rename = |from: &Path, to: &Path| {
            if is_new_copy(from) && refusals.get() > 0 {
                refusals.set(refusals.get() - 1);
                return Err(denied());
            }
            std::fs::rename(from, to)
        };
        install_launcher(&source, &target, true, rename, Duration::ZERO).unwrap();
        assert_eq!(refusals.get(), 0);
        only_launcher_remains(&target, "new");
    }

    #[test]
    fn a_launcher_that_cannot_be_moved_aside_is_left_in_place() {
        let (_root, source, target) = launcher_folder();
        let outcome = install_launcher(&source, &target, true, |from, to| if from.file_name().unwrap() == "engine" { Err(denied()) } else { std::fs::rename(from, to) }, Duration::ZERO);
        assert!(outcome.is_err());
        only_launcher_remains(&target, "old");
    }

    #[test]
    fn without_parking_one_rename_replaces_the_launcher() {
        let (_root, source, target) = launcher_folder();
        let destinations = Mutex::new(Vec::new());
        let rename = |from: &Path, to: &Path| {
            destinations.lock().unwrap().push(to.to_path_buf());
            std::fs::rename(from, to)
        };
        install_launcher(&source, &target, false, rename, Duration::ZERO).unwrap();
        assert_eq!(*destinations.lock().unwrap(), [target.clone()]);
        only_launcher_remains(&target, "new");
    }

    #[test]
    fn missing_codex_entry_is_recognized() {
        let fixture = fixture(|_| LoginReply { exit_code: 1, output: String::new(), error_output: "No MCP server named 'fawaly_team' found".into() });
        assert_eq!(fixture.link.entry(Agent::Codex).unwrap(), None);
    }

    #[test]
    fn a_program_with_a_settings_file_is_connected_through_it() {
        let fixture = fixture(|_| tools_reply());
        for primary in [Agent::Cursor, Agent::Copilot, Agent::Devin, Agent::Zed] {
            assert_eq!(fixture.link.state(primary), LinkState::Missing);
            fixture.link.connect(primary, &fixture.source).unwrap();
            assert_eq!(fixture.link.state(primary), LinkState::Connected, "{primary:?}");
            assert_eq!(fixture.link.enforces(primary), primary.takes_delegation_rules());
            assert!(fixture.link.disconnect(primary).unwrap());
            assert_eq!(fixture.link.state(primary), LinkState::Missing);
            assert!(!fixture.link.enforces(primary));
            assert!(!fixture.link.disconnect(primary).unwrap());
        }
        assert!(!config_dir(&fixture.link.engine, "Zed").join("AGENTS.md").exists(), "its instructions go too");
        assert!(fixture.calls.lock().unwrap().iter().all(|call| call[..2] == ["mcp", "--client"]), "only the engine was started");
    }

    #[test]
    fn instructions_leave_the_users_own_alone() {
        let fixture = fixture(|_| tools_reply());
        let block = InstructionBlock::of(Agent::Zed, &fixture.link.engine).unwrap();
        block.file.write_text("Mine.\n").unwrap();
        block.install().unwrap();
        block.install().unwrap();
        assert_eq!(block.file.text().unwrap().matches(BLOCK_START).count(), 1);
        block.remove().unwrap();
        assert_eq!(block.file.text().unwrap(), "Mine.\n");
    }

    #[test]
    fn another_tool_counts_as_connected_once_it_has_opened_the_team() {
        let fixture = fixture(|_| tools_reply());
        fixture.link.connect(Agent::Other, &fixture.source).unwrap();
        ClientSeen::note(&fixture.link.engine, Agent::Other, Some(&json!({"name": SETUP_NAME})));
        assert_eq!(fixture.link.state(Agent::Other), LinkState::Missing);
        ClientSeen::note(&fixture.link.engine, Agent::Other, Some(&json!({"name": "some-tool", "title": "Some Tool"})));
        assert_eq!(ClientSeen::load(&fixture.link.engine, Agent::Other).unwrap().name, "Some Tool");
        assert_eq!(fixture.link.state(Agent::Other), LinkState::Connected);
        assert!(ToolGuide::new(&fixture.link.engine).settings.contains("--client"));
        assert!(fixture.link.disconnect(Agent::Other).unwrap());
        assert_eq!(fixture.link.state(Agent::Other), LinkState::Missing);
    }
}
