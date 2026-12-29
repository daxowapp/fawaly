//! The team's hooks in the user's own settings of a program that can lead a team. MCP
//! instructions are only advice, and a model can skip them. These hooks give it its orders
//! when a conversation starts and with every request, hold its direct edits in an approved
//! project until it has delegated or the user has agreed, and look at who did the work.

use crate::client_link::{launcher_path, SERVER_NAME};
use crate::engine::Engine;
use crate::model::Agent;
use crate::server_file::{config_dir, shown};
use crate::settings_text::UserFile;
use crate::Result;
use serde_json::{json, Map, Value};
use std::path::PathBuf;

const ARGUMENTS: [&str; 5] = ["session-start", "prompt", "pre-tool-use", "post-tool-use", "stop"];
const CLAUDE_NAMES: [&str; 5] = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"];

/// How a program lists the handlers of an event.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Shape {
    /// In groups that share a matcher.
    Groups,
    /// Directly.
    Flat,
    /// All of them under one name of ours, next to those of others.
    Named,
}

pub struct HookFile {
    client: Agent,
    file: UserFile,
    launcher: String,
    /// The program's own names for the events, in the order of `ARGUMENTS`.
    names: [&'static str; 5],
    /// The tools that change files.
    matcher: &'static str,
    shape: Shape,
}

fn quoted(path: &str) -> String {
    format!("'{}'", path.replace('\'', "'\\''"))
}

/// Whether every shell on Windows takes this path without quotes around it. A "~" is plain:
/// it only means something at the start of a word, and short names have one.
fn is_plain(path: &str) -> bool {
    !path.chars().any(|character| character.is_whitespace() || "\"'&|<>()^%!;,=`$@{}[]+".contains(character))
}

/// The path with its folder in the short form when the long one needs quotes, which not
/// every program passes on to the shell unharmed. The file keeps its own name, because that
/// is how `is_ours` finds the hook again.
#[cfg(windows)]
fn plain_path(path: &str) -> String {
    use std::os::windows::ffi::{OsStrExt, OsStringExt};
    if is_plain(path) {
        return path.to_string();
    }
    let Some((folder, file)) = path.rsplit_once('\\') else { return path.to_string() };
    let wide: Vec<u16> = std::ffi::OsStr::new(folder).encode_wide().chain([0]).collect();
    let mut buffer = vec![0u16; 1024];
    // SAFETY: both buffers outlive the call, and the length given is the buffer's own.
    let length = unsafe { windows_sys::Win32::Storage::FileSystem::GetShortPathNameW(wide.as_ptr(), buffer.as_mut_ptr(), buffer.len() as u32) } as usize;
    if length == 0 || length >= buffer.len() {
        return path.to_string();
    }
    format!("{}\\{file}", std::ffi::OsString::from_wide(&buffer[..length]).to_string_lossy())
}

#[cfg(not(windows))]
fn plain_path(path: &str) -> String {
    path.to_string()
}

/// One hook as a program on Linux runs it. An app deleted by hand must not leave an error
/// on every edit.
fn unix_command(launcher: &str, client: Agent, argument: &str) -> String {
    let path = quoted(launcher);
    let name = if client == Agent::Claude { String::new() } else { format!("{} ", client.raw()) };
    // These refuse a hook that prints nothing.
    let otherwise = if matches!(client, Agent::Gemini | Agent::Cursor | Agent::Copilot) { "echo '{}'" } else { "true" };
    format!("[ -x {path} ] && {path} hook {name}{argument} 2>/dev/null || {otherwise}")
}

/// The same on Windows, where each program picks a shell of its own.
fn windows_command(launcher: &str, client: Agent, argument: &str) -> String {
    let name = client.raw();
    // A folder with a space in its name needs quotes when there is no short name for it.
    let path = plain_path(launcher);
    let path = if is_plain(&path) { path } else { format!("\"{path}\"") };
    match client {
        // Both hand the line to cmd.
        Agent::Codex => format!("if exist {path} ({path} hook {name} {argument} 2>nul)"),
        Agent::Gemini => format!("if exist {path} ({path} hook {name} {argument} 2>nul) else (echo {{}})"),
        // PowerShell runs it, and a hook that ends in an error refuses the edit. Its single
        // quotes keep those around the path.
        Agent::Copilot => format!("cmd /c 'if exist {path} ({path} hook {name} {argument} 2>nul) else (echo {{}})'", path = path.replace('\'', "''")),
        // Its shell is not documented. This works in cmd and PowerShell, and an error in
        // any other lets the work go on.
        _ => format!("{path} hook {name} {argument}"),
    }
}

impl HookFile {
    /// None for a program without such hooks.
    pub fn of(client: Agent, engine: &Engine) -> Option<Self> {
        if !client.takes_delegation_rules() {
            return None;
        }
        let home = &engine.home;
        let (path, names, matcher, shape): (PathBuf, _, _, _) = match client {
            Agent::Claude => (home.join(".claude").join("settings.json"), CLAUDE_NAMES, "Edit|Write|MultiEdit|NotebookEdit", Shape::Groups),
            Agent::Codex => (home.join(".codex").join("hooks.json"), CLAUDE_NAMES, "Edit|Write|apply_patch", Shape::Groups),
            Agent::Devin => (config_dir(engine, "devin").join("config.json"), CLAUDE_NAMES, "^(write|edit|apply_patch|notebook_edit)$", Shape::Groups),
            Agent::Cursor => (home.join(".cursor").join("hooks.json"), ["sessionStart", "beforeSubmitPrompt", "preToolUse", "postToolUse", "stop"], "Write", Shape::Flat),
            Agent::Copilot => (
                home.join(".copilot").join("hooks").join("fawaly-team.json"),
                ["sessionStart", "userPromptSubmitted", "preToolUse", "postToolUse", "agentStop"],
                "create|edit|str_replace_editor|apply_patch",
                Shape::Flat,
            ),
            Agent::Gemini => {
                (home.join(".gemini").join("config").join("hooks.json"), ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"], "write_file|edit_file", Shape::Named)
            }
            _ => return None,
        };
        let unreadable = format!("{}'s settings file could not be read, so it was left as it is. Fix {} and retry.", client.label(), shown(engine, &path));
        Some(Self { client, file: UserFile::new(path, unreadable), launcher: launcher_path(engine).to_string_lossy().to_string(), names, matcher, shape })
    }

    /// The file belongs to this app alone.
    fn is_own(&self) -> bool {
        self.client == Agent::Copilot
    }

    fn handler(&self, argument: &str) -> Value {
        let seconds = if self.client == Agent::Copilot { "timeoutSec" } else { "timeout" };
        let mut handler = Map::new();
        handler.insert("type".into(), json!("command"));
        if cfg!(windows) && self.client == Agent::Claude {
            // Without Git Bash a shell command would run in PowerShell, so none is used.
            handler.insert("command".into(), json!(self.launcher));
            handler.insert("args".into(), json!(["hook", argument]));
        } else if cfg!(windows) {
            let key = if self.client == Agent::Copilot { "powershell" } else { "command" };
            handler.insert(key.into(), json!(windows_command(&self.launcher, self.client, argument)));
        } else {
            handler.insert("command".into(), json!(unix_command(&self.launcher, self.client, argument)));
        }
        handler.insert(seconds.into(), json!(10));
        Value::Object(handler)
    }

    /// What each event holds of ours.
    fn wanted(&self) -> impl Iterator<Item = (&'static str, Value)> + '_ {
        self.names.iter().zip(ARGUMENTS).map(|(name, argument)| {
            let matcher = argument.ends_with("tool-use").then_some(self.matcher);
            let mut group = match self.shape {
                Shape::Named if matcher.is_none() => self.handler(argument),
                Shape::Groups | Shape::Named => json!({"hooks": [self.handler(argument)]}),
                Shape::Flat => self.handler(argument),
            };
            if let (Some(matcher), Some(group)) = (matcher, group.as_object_mut()) {
                group.insert("matcher".into(), json!(matcher));
            }
            (*name, group)
        })
    }

    /// Whatever version of the app wrote it.
    fn is_ours(&self, handler: &Value) -> bool {
        let command = |key: &str| handler.get(key).and_then(Value::as_str).unwrap_or_default();
        if command("command") == self.launcher {
            return handler.pointer("/args/0").and_then(Value::as_str) == Some("hook");
        }
        ["command", "powershell"].into_iter().map(command).any(|command| {
            command.contains(&format!("{} hook ", quoted(&self.launcher))) || (cfg!(windows) && command.replace('"', "").contains(&format!("{} hook ", crate::paths::exe_name(crate::client_link::ENGINE_NAME))))
        })
    }

    /// Drops only this app's handlers, and a group or event only when that empties it.
    fn strip(&self, settings: &mut Map<String, Value>) -> bool {
        if self.shape == Shape::Named {
            return settings.shift_remove(SERVER_NAME).is_some();
        }
        let Some(hooks) = settings.get_mut("hooks").and_then(Value::as_object_mut) else { return false };
        let mut emptied = Vec::new();
        let mut found = false;
        for (event, groups) in hooks.iter_mut() {
            let Some(groups) = groups.as_array_mut() else { continue };
            let before = groups.len();
            groups.retain_mut(|group| {
                let Some(handlers) = group.get_mut("hooks").and_then(Value::as_array_mut) else {
                    let ours = self.is_ours(group);
                    found |= ours;
                    return !ours;
                };
                let had = handlers.len();
                handlers.retain(|handler| !self.is_ours(handler));
                found |= handlers.len() != had;
                handlers.len() == had || !handlers.is_empty()
            });
            if groups.is_empty() && before > 0 {
                emptied.push(event.clone());
            }
        }
        for event in emptied {
            hooks.shift_remove(&event);
        }
        if found && hooks.is_empty() {
            settings.shift_remove("hooks");
        }
        found
    }

    pub fn install(&self) -> Result<()> {
        let mut settings = self.file.read()?;
        if self.is_in(&settings) {
            return Ok(());
        }
        self.strip(&mut settings);
        if self.shape == Shape::Named {
            let hooks = self.wanted().map(|(event, group)| (event.to_string(), json!([group]))).collect();
            settings.insert(SERVER_NAME.into(), Value::Object(hooks));
            return self.file.write(&settings);
        }
        // The programs with a flat list refuse a file that does not say its version.
        if self.shape == Shape::Flat && !settings.contains_key("version") {
            settings.insert("version".into(), json!(1));
        }
        let hooks = settings.entry("hooks").or_insert_with(|| json!({})).as_object_mut().ok_or_else(|| self.file.unreadable())?;
        for (event, group) in self.wanted() {
            hooks.entry(event).or_insert_with(|| json!([])).as_array_mut().ok_or_else(|| self.file.unreadable())?.push(group);
        }
        self.file.write(&settings)
    }

    pub fn installed(&self) -> bool {
        self.file.read().is_ok_and(|settings| settings.get("disableAllHooks") != Some(&json!(true)) && self.is_in(&settings))
    }

    fn is_in(&self, settings: &Map<String, Value>) -> bool {
        let hooks = settings.get(if self.shape == Shape::Named { SERVER_NAME } else { "hooks" });
        self.wanted().all(|(event, wanted)| {
            let groups = hooks.and_then(|hooks| hooks.get(event)).and_then(Value::as_array);
            groups.into_iter().flatten().any(|group| {
                // The user may have put a handler of their own beside ours.
                match (group.get("hooks").and_then(Value::as_array), wanted.pointer("/hooks/0")) {
                    (Some(handlers), Some(handler)) => group.get("matcher") == wanted.get("matcher") && handlers.contains(handler),
                    _ => *group == wanted,
                }
            })
        })
    }

    pub fn remove(&self) -> Result<bool> {
        let mut settings = self.file.read()?;
        if !self.strip(&mut settings) {
            return Ok(false);
        }
        if self.is_own() && !settings.contains_key("hooks") {
            std::fs::remove_file(&self.file.path)?;
        } else {
            self.file.write(&settings)?;
        }
        Ok(true)
    }

    /// The line the program gives to its shell for one event.
    pub fn line(&self, argument: &str) -> String {
        let handler = self.handler(argument);
        ["powershell", "command"].into_iter().find_map(|key| handler[key].as_str()).unwrap_or_default().to_string()
    }

    /// How this app's hooks are told apart in a list the program gives.
    pub fn names_ours(&self, command: &str) -> bool {
        self.is_ours(&json!({"command": command}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secrets::MemorySecrets;
    use std::sync::Arc;

    const LEADS: [Agent; 6] = [Agent::Claude, Agent::Codex, Agent::Gemini, Agent::Copilot, Agent::Devin, Agent::Cursor];

    fn engine() -> (tempfile::TempDir, Engine) {
        let base = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(base.path()).unwrap().join("my home");
        std::fs::create_dir_all(&home).unwrap();
        (base, Engine::with(home.join("data"), home, Arc::new(MemorySecrets::default())))
    }

    #[test]
    fn hooks_go_in_once_and_come_out_without_a_trace() {
        let (_base, engine) = engine();
        for client in LEADS.into_iter().filter(|client| client.takes_delegation_rules()) {
            let hooks = HookFile::of(client, &engine).unwrap();
            let mine = json!({"theme": "dark", "hooks": {hooks.names[2]: [{"matcher": "Bash", "hooks": [{"type": "command", "command": "mine"}]}], "Other": []}, "version": 1, "last": true});
            hooks.file.write(mine.as_object().unwrap()).unwrap();
            assert!(!hooks.installed(), "{client:?}");
            hooks.install().unwrap();
            hooks.install().unwrap();
            assert!(hooks.installed(), "{client:?}");
            let settings = Value::Object(hooks.file.read().unwrap());
            let events = &settings[if client == Agent::Gemini { SERVER_NAME } else { "hooks" }];
            assert_eq!(events[hooks.names[2]].as_array().unwrap().len(), if client == Agent::Gemini { 1 } else { 2 });
            assert!(hooks.remove().unwrap());
            assert!(!hooks.installed());
            assert_eq!(Value::Object(hooks.file.read().unwrap()), mine, "{client:?}");
            assert!(!hooks.remove().unwrap());
        }
    }

    #[test]
    fn a_file_of_our_own_is_deleted_with_the_hooks() {
        let (_base, engine) = engine();
        let hooks = HookFile::of(Agent::Copilot, &engine).unwrap();
        hooks.install().unwrap();
        assert_eq!(hooks.file.read().unwrap()["version"], 1);
        assert!(hooks.remove().unwrap());
        assert!(!hooks.file.path.exists());
    }

    #[test]
    fn programs_without_hooks_have_none() {
        let (_base, engine) = engine();
        for client in [Agent::Zed, Agent::Other, Agent::Kimi] {
            assert!(HookFile::of(client, &engine).is_none());
        }
    }

    #[test]
    fn a_settings_file_that_cannot_be_read_is_not_replaced() {
        let (_base, engine) = engine();
        let hooks = HookFile::of(Agent::Claude, &engine).unwrap();
        hooks.file.write_text("{ // comment\n}").unwrap();
        assert!(hooks.install().unwrap_err().to_string().contains("settings.json"));
        assert_eq!(hooks.file.text().unwrap(), "{ // comment\n}");
    }

    #[test]
    fn windows_commands_need_no_quotes_that_a_shell_could_lose() {
        let path = r"C:\Users\Mona\AppData\Roaming\SudoInterns\bin\sudo-interns-engine.exe";
        assert_eq!(windows_command(path, Agent::Gemini, "stop"), format!("if exist {path} ({path} hook gemini stop 2>nul) else (echo {{}})"));
        assert_eq!(windows_command(path, Agent::Devin, "stop"), format!("{path} hook devin stop"));
        assert!(!is_plain(r"C:\Users\Mona Ali\x.exe"));
        assert!(is_plain(r"C:\Users\MONAAL~1\x.exe"), "a short name must stay unquoted");
        assert_eq!(windows_command(path, Agent::Copilot, "stop"), format!("cmd /c 'if exist {path} ({path} hook copilot stop 2>nul) else (echo {{}})'"));
        assert!(is_plain(r"C:\Users\منى\x.exe"));
    }

    /// Runs what was written the way the program would, against a stand-in engine.
    #[cfg(unix)]
    #[test]
    fn the_command_reaches_the_engine_and_survives_without_it() {
        let (_base, engine) = engine();
        let run = |client: Agent| {
            let command = HookFile::of(client, &engine).unwrap().handler("stop");
            let output = std::process::Command::new("/bin/sh").args(["-c", command["command"].as_str().unwrap()]).output().unwrap();
            assert!(output.status.success());
            String::from_utf8(output.stdout).unwrap().trim().to_string()
        };
        assert_eq!((run(Agent::Gemini), run(Agent::Codex)), ("{}".to_string(), String::new()));
        let launcher = launcher_path(&engine);
        std::fs::create_dir_all(launcher.parent().unwrap()).unwrap();
        std::fs::write(&launcher, "#!/bin/sh\necho \"$@\"\n").unwrap();
        crate::paths::set_executable(&launcher).unwrap();
        assert_eq!((run(Agent::Gemini), run(Agent::Claude)), ("hook gemini stop".to_string(), "hook stop".to_string()));
    }

    #[cfg(unix)]
    #[test]
    fn a_linked_settings_file_stays_a_link() {
        let (_base, engine) = engine();
        let real = engine.home.join("dotfiles.json");
        std::fs::write(&real, "{}").unwrap();
        std::fs::create_dir_all(engine.home.join(".claude")).unwrap();
        let link = engine.home.join(".claude/settings.json");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        HookFile::of(Agent::Claude, &engine).unwrap().install().unwrap();
        assert!(std::fs::symlink_metadata(&link).unwrap().is_symlink());
        assert!(std::fs::read_to_string(&real).unwrap().contains("pre-tool-use"));
    }
}
