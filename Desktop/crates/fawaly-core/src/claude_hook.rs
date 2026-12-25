//! Hooks in the user's Claude Code settings that make the team part of the work.
//! MCP instructions are only advice, and a model can skip them. These hooks give
//! Claude Code its orders when a session starts and with every request, hold its
//! direct edits in an approved project until it has delegated or the user has
//! agreed, and tell the user after each reply who did the work.
//! Every failure in here lets the work go on.

use crate::bridge::Bridge;
use crate::client_link::launcher_path;
use crate::engine::{same_or_under, Engine};
use crate::log::TeamJobLog;
use crate::model::{AdvisorMode, Agent, TeamJob, WorkshopState};
use crate::store::WorkshopStore;
use crate::{paths, Error, Result};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};

const EDIT_TOOLS: &str = "Edit|Write|MultiEdit|NotebookEdit";
/// Claude Code event, the argument the engine receives, and the tools it covers.
const EVENTS: [(&str, &str, Option<&str>); 5] = [
    ("SessionStart", "session-start", None),
    ("UserPromptSubmit", "prompt", None),
    ("PreToolUse", "pre-tool-use", Some(EDIT_TOOLS)),
    ("PostToolUse", "post-tool-use", Some(EDIT_TOOLS)),
    ("Stop", "stop", None),
];
/// Edits this small are quicker to make than to explain to a worker.
const SMALL_EDIT_LINES: usize = 5;
const SMALL_EDITS_PER_REQUEST: u32 = 3;
const SESSION_DAYS: i64 = 7;

fn settings_file(engine: &Engine) -> PathBuf {
    let file = engine.home.join(".claude").join("settings.json");
    // Some people keep this file in a dotfiles folder and link to it.
    dunce::canonicalize(&file).unwrap_or(file)
}

fn unreadable() -> Error {
    Error::invalid("Claude Code's settings file could not be read, so it was left as it is. Fix ~/.claude/settings.json and retry.")
}

fn read_settings(file: &Path) -> Result<Map<String, Value>> {
    match std::fs::read(file) {
        Ok(data) if data.iter().all(u8::is_ascii_whitespace) => Ok(Map::new()),
        Ok(data) => serde_json::from_slice(&data).map_err(|_| unreadable()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(Map::new()),
        Err(_) => Err(unreadable()),
    }
}

/// The file belongs to the user, so its permissions are kept.
fn write_settings(file: &Path, settings: &Map<String, Value>) -> Result<()> {
    let folder = file.parent().ok_or_else(unreadable)?;
    std::fs::create_dir_all(folder)?;
    let temporary = folder.join(format!(".settings-{}.tmp", uuid::Uuid::new_v4()));
    let outcome = (|| -> Result<()> {
        std::fs::write(&temporary, serde_json::to_string_pretty(settings)? + "\n")?;
        match std::fs::metadata(file) {
            Ok(existing) => std::fs::set_permissions(&temporary, existing.permissions())?,
            Err(_) => paths::set_private(&temporary, false)?,
        }
        std::fs::rename(&temporary, file)?;
        Ok(())
    })();
    if outcome.is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
    outcome
}

fn quoted(path: &str) -> String {
    format!("'{}'", path.replace('\'', "'\\''"))
}

fn handler(launcher: &str, argument: &str) -> Value {
    if cfg!(windows) {
        // Without Git Bash a shell command would run in PowerShell, so none is used.
        return json!({"type": "command", "command": launcher, "args": ["hook", argument], "timeout": 10});
    }
    let path = quoted(launcher);
    // An app deleted by hand must not leave an error on every edit.
    json!({"type": "command", "command": format!("[ -x {path} ] && {path} hook {argument} || true"), "timeout": 10})
}

fn is_ours(entry: &Value, launcher: &str) -> bool {
    let command = entry.get("command").and_then(Value::as_str).unwrap_or_default();
    command.contains(&format!("{} hook ", quoted(launcher))) || (command == launcher && entry.pointer("/args/0").and_then(Value::as_str) == Some("hook"))
}

/// Drops only this app's handlers. Returns whether there were any.
fn strip(settings: &mut Map<String, Value>, launcher: &str) -> bool {
    let Some(hooks) = settings.get_mut("hooks").and_then(Value::as_object_mut) else { return false };
    let mut found = false;
    for groups in hooks.values_mut().filter_map(Value::as_array_mut) {
        groups.retain_mut(|group| {
            let Some(handlers) = group.get_mut("hooks").and_then(Value::as_array_mut) else { return true };
            let before = handlers.len();
            handlers.retain(|entry| !is_ours(entry, launcher));
            found |= handlers.len() != before;
            handlers.len() == before || !handlers.is_empty()
        });
    }
    if found {
        hooks.retain(|_, groups| groups.as_array().is_none_or(|groups| !groups.is_empty()));
        if hooks.is_empty() {
            settings.shift_remove("hooks");
        }
    }
    found
}

pub fn install(engine: &Engine) -> Result<()> {
    let file = settings_file(engine);
    let saved = read_settings(&file)?;
    let mut settings = saved.clone();
    let launcher = launcher_path(engine).to_string_lossy().to_string();
    strip(&mut settings, &launcher);
    let hooks = settings.entry("hooks").or_insert_with(|| json!({})).as_object_mut().ok_or_else(unreadable)?;
    for (event, argument, matcher) in EVENTS {
        let mut group = Map::new();
        if let Some(matcher) = matcher {
            group.insert("matcher".into(), json!(matcher));
        }
        group.insert("hooks".into(), json!([handler(&launcher, argument)]));
        hooks.entry(event).or_insert_with(|| json!([])).as_array_mut().ok_or_else(unreadable)?.push(Value::Object(group));
    }
    if settings == saved { Ok(()) } else { write_settings(&file, &settings) }
}

pub fn installed(engine: &Engine) -> bool {
    let launcher = launcher_path(engine).to_string_lossy().to_string();
    let Ok(settings) = read_settings(&settings_file(engine)) else { return false };
    if settings.get("disableAllHooks").and_then(Value::as_bool) == Some(true) {
        return false;
    }
    EVENTS.iter().all(|(event, argument, matcher)| {
        let wanted = handler(&launcher, argument);
        let groups = settings.get("hooks").and_then(|hooks| hooks.get(event)).and_then(Value::as_array);
        groups.into_iter().flatten().any(|group| {
            group.get("matcher").and_then(Value::as_str) == *matcher && group.get("hooks").and_then(Value::as_array).is_some_and(|handlers| handlers.contains(&wanted))
        })
    })
}

pub fn remove(engine: &Engine) -> Result<bool> {
    let file = settings_file(engine);
    let mut settings = read_settings(&file)?;
    let found = strip(&mut settings, &launcher_path(engine).to_string_lossy());
    if found {
        write_settings(&file, &settings)?;
    }
    Ok(found)
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Held {
    #[default]
    NotYet,
    Refused,
    Asked,
    Allowed,
}

/// What one Claude Code conversation has done. Holds no text from it.
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Session {
    started: DateTime<Utc>,
    /// When the user's latest request came in. Each request is its own piece of work.
    request: DateTime<Utc>,
    seen: DateTime<Utc>,
    held: Held,
    /// Files changed without a worker, for the latest request and in total.
    direct: u32,
    direct_total: u32,
}

impl Session {
    fn new() -> Self {
        let now = Utc::now();
        Self { started: now, request: now, seen: now, held: Held::NotYet, direct: 0, direct_total: 0 }
    }

    /// Work handed over for the latest request. Work from an earlier one still
    /// counts while it runs or waits for this primary's review.
    fn delegated(&self, engine: &Engine) -> Result<Vec<TeamJob>> {
        let mut jobs = TeamJobLog::new(&engine.root).recent(50)?;
        jobs.retain(|job| {
            job.primary == Some(Agent::Claude)
                && job.started >= self.started
                && (job.started >= self.request || job.status == "running" || job.review_required || job.finished.is_some_and(|finished| finished >= self.request))
        });
        Ok(jobs)
    }
}

fn sessions_folder(engine: &Engine) -> PathBuf {
    engine.root.join("claude-sessions")
}

fn session_file(engine: &Engine, input: &Value) -> Option<PathBuf> {
    let id = input.get("session_id").and_then(Value::as_str)?;
    let safe = !id.is_empty() && id.len() <= 64 && id.bytes().all(|byte| byte.is_ascii_alphanumeric() || byte == b'-');
    safe.then(|| sessions_folder(engine).join(format!("{id}.json")))
}

fn load_session(file: &Path) -> Option<Session> {
    serde_json::from_slice(&std::fs::read(file).ok()?).ok()
}

fn save_session(file: &Path, session: &Session) -> Option<()> {
    paths::write_atomic(file, &serde_json::to_vec(session).ok()?).ok()
}

fn forget_old_sessions(engine: &Engine) {
    let Ok(entries) = std::fs::read_dir(sessions_folder(engine)) else { return };
    for entry in entries.flatten() {
        if load_session(&entry.path()).is_none_or(|session| Utc::now() - session.seen > Duration::days(SESSION_DAYS)) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// The real location of a file that may not exist yet.
fn located(path: &Path) -> Option<PathBuf> {
    if !path.is_absolute() {
        return None;
    }
    let mut missing = Vec::new();
    let mut current = path;
    loop {
        if let Ok(real) = dunce::canonicalize(current) {
            return Some(missing.iter().rev().fold(real, |base, name| base.join(name)));
        }
        missing.push(current.file_name()?.to_os_string());
        current = current.parent()?;
    }
}

fn names(agents: &[Agent]) -> String {
    agents.iter().map(|agent| agent.label()).collect::<Vec<_>>().join(", ")
}

fn session_start(bridge: &Bridge, state: &WorkshopState, input: &Value) -> Option<Value> {
    let engine = &bridge.engine;
    forget_old_sessions(engine);
    if let Some(file) = session_file(engine, input) {
        // A resumed or compacted conversation keeps what it already did.
        if load_session(&file).is_none() {
            save_session(&file, &Session::new());
        }
    }
    let team = state.team.as_ref()?;
    let (ready, waiting): (Vec<Agent>, Vec<Agent>) = team.supporters().into_iter().partition(|agent| bridge.is_ready(*agent));
    let workers: Vec<Agent> = team.workers.iter().copied().filter(|agent| ready.contains(agent)).collect();
    let mut text = String::from("The user set up a Fawaly team in Sudo Interns and wants you to use it. You are its primary agent, and it is reached through the fawaly_team MCP tools.");
    if workers.is_empty() {
        text += " No worker is connected right now, so do the work yourself.";
    } else {
        text += &format!(" Workers ready now: {}.", names(&workers));
        text += " For any request that changes files or needs real investigation, call roster_get and delegate the work before editing anything yourself. Then inspect the changed files, run checks and record a review.";
        if !state.allow_direct_edits {
            text += " In projects the user approved, your direct edits are held until you have delegated.";
        }
    }
    if let Some(advisor) = team.advisor.filter(|advisor| ready.contains(advisor) && state.advisors.mode == AdvisorMode::Important) {
        text += &format!(" Consult {} on your plan before the first project delegation.", advisor.label());
    }
    if !waiting.is_empty() {
        text += &format!(" Not connected: {}. If the user expects them, tell the user to open Sudo Interns and press Fix everything.", names(&waiting));
    }
    let mut notice = match (workers.is_empty(), state.arabic) {
        (false, true) => format!("الفواعلي شغّال. Claude هيوزّع الشغل على: {}.", names(&workers)),
        (false, false) => format!("Sudo Interns is on. Claude will hand work to: {}.", names(&workers)),
        (true, true) => "الفواعلي متوصل، بس مفيش عامل جاهز، فالشغل مش هيتوزّع. افتح التطبيق واضغط «صلّح كل حاجة».".to_string(),
        (true, false) => "Sudo Interns is connected, but no worker is ready, so no work will be handed over. Open the app and press Fix everything.".to_string(),
    };
    if !workers.is_empty() && !waiting.is_empty() {
        notice += &if state.arabic { format!(" مش متوصل: {}.", names(&waiting)) } else { format!(" Not connected: {}.", names(&waiting)) };
    }
    if !workers.is_empty() && engine.workspaces().is_ok_and(|projects| projects.is_empty()) {
        notice += if state.arabic { " لسه مفيش فولدر مشروع مسموح للعمال يعدّلوا فيه." } else { " No project folder is approved for workers to edit yet." };
    }
    Some(json!({"systemMessage": notice, "hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": text}}))
}

/// Every request restates the order, because a long conversation forgets its start.
fn prompt_submitted(bridge: &Bridge, state: &WorkshopState, input: &Value) -> Option<Value> {
    let file = session_file(&bridge.engine, input)?;
    let now = Utc::now();
    let session = Session { request: now, seen: now, held: Held::NotYet, direct: 0, ..load_session(&file).unwrap_or_else(Session::new) };
    save_session(&file, &session);
    let workers: Vec<Agent> = state.team.as_ref()?.workers.iter().copied().filter(|agent| bridge.is_ready(*agent)).collect();
    if workers.is_empty() {
        return None;
    }
    let text = format!(
        "Fawaly is on for this request. If it needs file changes or investigation, split it into bounded pieces and hand them to the team with the fawaly_team delegate tool ({}) before doing any of it yourself, then review the results. Answer questions and make one-line changes directly.",
        names(&workers)
    );
    Some(json!({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": text}}))
}

fn decision(kind: &str, reason: String) -> Option<Value> {
    Some(json!({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": kind, "permissionDecisionReason": reason}}))
}

fn edited_file(input: &Value) -> Option<PathBuf> {
    let tool = input.get("tool_input")?;
    located(Path::new(tool.get("file_path").or_else(|| tool.get("notebook_path"))?.as_str()?))
}

fn is_small(input: &Value) -> bool {
    let lines = |field: &str| input.pointer(&format!("/tool_input/{field}")).and_then(Value::as_str).map(|text| text.lines().count());
    let whole_file = input.pointer("/tool_input/replace_all").and_then(Value::as_bool) == Some(true);
    !whole_file && matches!((lines("old_string"), lines("new_string")), (Some(old), Some(new)) if old <= SMALL_EDIT_LINES && new <= SMALL_EDIT_LINES)
}

fn pre_tool_use(bridge: &Bridge, state: &WorkshopState, input: &Value) -> Option<Value> {
    if state.allow_direct_edits {
        return None;
    }
    let engine = &bridge.engine;
    let target = edited_file(input)?;
    let project = engine.workspaces().ok()?.into_iter().find(|project| same_or_under(&target, Path::new(project)))?;
    let file = session_file(engine, input)?;
    let mut session = load_session(&file).unwrap_or_else(Session::new);
    let small = is_small(input) && session.direct < SMALL_EDITS_PER_REQUEST;
    if small || session.held == Held::Allowed || !session.delegated(engine).ok()?.is_empty() {
        return None;
    }
    let workers = bridge.project_workers().ok()?;
    if workers.is_empty() {
        return None;
    }
    let repeated = session.held != Held::NotYet;
    session.held = if repeated { Held::Asked } else { Held::Refused };
    // An edit is never held on a record that could not be kept, or it could be held forever.
    save_session(&file, &session)?;
    if repeated {
        return decision(
            "ask",
            if state.arabic {
                format!("الفواعلي: Claude عايز يعدّل بنفسه من غير ما يوزّع الشغل على الفريق ({}). توافق؟", names(&workers))
            } else {
                format!("Sudo Interns: Claude wants to edit this itself instead of delegating to your team ({}). Allow it?", names(&workers))
            },
        );
    }
    decision(
        "deny",
        format!(
            "The user's Fawaly team does the editing in this project. Call the fawaly_team delegate tool with cwd \"{project}\" and a precise brief (ready: {}), then inspect and review the result. After you have delegated, you can edit here to fix or finish the work. If this is one small change the user spelled out, make the edit again and the user will be asked.",
            names(&workers)
        ),
    )
}

/// Counts an edit Claude Code made itself. One that went through after the user was
/// asked means they agreed, so they are not asked again for the same request.
fn post_tool_use(bridge: &Bridge, input: &Value) -> Option<Value> {
    let file = session_file(&bridge.engine, input)?;
    let target = edited_file(input)?;
    if !bridge.engine.workspaces().ok()?.iter().any(|project| same_or_under(&target, Path::new(project))) {
        return None;
    }
    let mut session = load_session(&file)?;
    if session.held == Held::Asked {
        session.held = Held::Allowed;
    }
    session.direct += 1;
    session.direct_total += 1;
    session.seen = Utc::now();
    save_session(&file, &session);
    None
}

/// Tells the user who did the work. A reply that changed nothing says nothing.
fn stopped(bridge: &Bridge, state: &WorkshopState, input: &Value) -> Option<Value> {
    let session = load_session(&session_file(&bridge.engine, input)?)?;
    let jobs = session.delegated(&bridge.engine).ok()?;
    let mut by_worker: Vec<(Agent, usize)> = Vec::new();
    for job in &jobs {
        match by_worker.iter_mut().find(|(agent, _)| *agent == job.worker) {
            Some((_, count)) => *count += 1,
            None => by_worker.push((job.worker, 1)),
        }
    }
    let workers = by_worker.iter().map(|(agent, count)| format!("{} × {count}", agent.label())).collect::<Vec<_>>().join(", ");
    let direct = session.direct;
    let notice = match (jobs.is_empty(), direct, state.arabic) {
        (true, 0, _) => return None,
        (true, _, true) => format!("الفواعلي: الطلب ده ما اتوزّعش. Claude عمل {direct} تعديل بنفسه."),
        (true, _, false) => format!("Sudo Interns: nothing was handed over for this request. Claude made {direct} edits itself."),
        (false, 0, true) => format!("الفواعلي: الشغل اتوزّع على {workers}."),
        (false, 0, false) => format!("Sudo Interns: work was handed to {workers}."),
        (false, _, true) => format!("الفواعلي: الشغل اتوزّع على {workers}. وClaude عمل {direct} تعديل بنفسه."),
        (false, _, false) => format!("Sudo Interns: work was handed to {workers}. Claude also made {direct} edits itself."),
    };
    Some(json!({"systemMessage": notice}))
}

/// Shown in the app, so the user can tell whether the team is really being used.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Pulse {
    /// None until Claude Code has opened a conversation with the team connected.
    pub last_seen: Option<DateTime<Utc>>,
    /// Over the past week.
    pub delegated: usize,
    pub direct_edits: u32,
}

pub fn pulse(engine: &Engine) -> Result<Pulse> {
    let sessions: Vec<Session> = std::fs::read_dir(sessions_folder(engine)).into_iter().flatten().flatten().filter_map(|entry| load_session(&entry.path())).collect();
    let since = Utc::now() - Duration::days(SESSION_DAYS);
    let delegated = TeamJobLog::new(&engine.root).recent(500)?.iter().filter(|job| job.primary == Some(Agent::Claude) && job.started >= since).count();
    Ok(Pulse { last_seen: sessions.iter().map(|session| session.seen).max(), delegated, direct_edits: sessions.iter().map(|session| session.direct_total).sum() })
}

/// What to print for a hook event, if anything. None lets Claude Code carry on.
pub fn respond(bridge: &Bridge, event: &str, input: &[u8]) -> Option<Value> {
    let state = WorkshopStore::new(&bridge.engine.root).load().ok()?;
    if state.team.as_ref()?.primary != Agent::Claude {
        return None;
    }
    let input: Value = serde_json::from_slice(input).ok()?;
    match event {
        "session-start" => session_start(bridge, &state, &input),
        "prompt" => prompt_submitted(bridge, &state, &input),
        "stop" => stopped(bridge, &state, &input),
        "pre-tool-use" => pre_tool_use(bridge, &state, &input),
        "post-tool-use" => post_tool_use(bridge, &input),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::TeamSettings;
    use crate::secrets::MemorySecrets;
    use std::sync::Arc;

    struct Fixture {
        _base: tempfile::TempDir,
        bridge: Bridge,
        project: PathBuf,
    }

    fn fixture(ready: bool) -> Fixture {
        let base = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(base.path()).unwrap().join("home");
        let project = home.join("code/demo");
        std::fs::create_dir_all(&project).unwrap();
        let engine = Engine::with(home.join(".local/share/data"), home, Arc::new(MemorySecrets::default()));
        engine.allow_workspace(&project.to_string_lossy()).unwrap();
        let state = WorkshopState { team: Some(TeamSettings { primary: Agent::Claude, advisor: None, workers: vec![Agent::Kimi] }), ..Default::default() };
        WorkshopStore::new(&engine.root).save(&state).unwrap();
        let bridge = Bridge::with_doubles(engine, Some(Agent::Claude), Arc::new(|_, _, _, _, _, _| Err(Error::invalid("unused"))), Arc::new(move |_| ready));
        Fixture { _base: base, bridge, project }
    }

    fn edit(fixture: &Fixture, event: &str, file: &Path) -> Option<String> {
        let input = json!({"session_id": "s-1", "tool_name": "Edit", "tool_input": {"file_path": file}});
        respond(&fixture.bridge, event, input.to_string().as_bytes()).and_then(|value| value.pointer("/hookSpecificOutput/permissionDecision").and_then(Value::as_str).map(str::to_string))
    }

    fn start(fixture: &Fixture) -> Option<Value> {
        respond(&fixture.bridge, "session-start", br#"{"session_id":"s-1"}"#)
    }

    fn hand_over(fixture: &Fixture) {
        let job = TeamJob {
            id: uuid::Uuid::new_v4(),
            primary: Some(Agent::Claude),
            worker: Agent::Kimi,
            title: "t".into(),
            status: "failed".into(),
            started: Utc::now(),
            finished: Some(Utc::now()),
            result: None,
            review_required: false,
            reviews: Vec::new(),
            confinement: None,
            git_changes: Vec::new(),
            git_scan_incomplete: false,
            changed_files: None,
            changed_file_count: None,
        };
        TeamJobLog::new(&fixture.bridge.engine.root).save(&job).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(5));
    }

    fn event(fixture: &Fixture, name: &str) -> Option<Value> {
        respond(&fixture.bridge, name, br#"{"session_id":"s-1"}"#)
    }

    #[test]
    fn a_direct_edit_is_held_until_work_is_delegated() {
        let fixture = fixture(true);
        let file = fixture.project.join("src/new.rs");
        start(&fixture).unwrap();
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("deny"));
        hand_over(&fixture);
        assert_eq!(edit(&fixture, "pre-tool-use", &file), None, "even a failed delegation must not block the work");
        event(&fixture, "prompt").unwrap();
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("deny"), "the next request is new work");
    }

    #[test]
    fn a_few_small_edits_do_not_need_a_worker() {
        let fixture = fixture(true);
        let small = json!({"session_id": "s-1", "tool_input": {"file_path": fixture.project.join("a.txt"), "old_string": "a", "new_string": "b"}}).to_string();
        for _ in 0..SMALL_EDITS_PER_REQUEST {
            assert!(respond(&fixture.bridge, "pre-tool-use", small.as_bytes()).is_none());
            start(&fixture);
            respond(&fixture.bridge, "post-tool-use", small.as_bytes());
        }
        assert!(respond(&fixture.bridge, "pre-tool-use", small.as_bytes()).is_some(), "many small edits are one large one");
    }

    #[test]
    fn the_user_sees_who_did_the_work() {
        let fixture = fixture(true);
        let said = |name: &str| event(&fixture, name).and_then(|value| value["systemMessage"].as_str().map(str::to_string));
        assert!(said("session-start").unwrap().contains("hand work to: Kimi"));
        assert!(pulse(&fixture.bridge.engine).unwrap().last_seen.is_some());
        event(&fixture, "prompt").unwrap();
        assert_eq!(said("stop"), None, "a plain answer needs no report");
        edit(&fixture, "post-tool-use", &fixture.project.join("a.txt"));
        assert!(said("stop").unwrap().contains("nothing was handed over"));
        hand_over(&fixture);
        assert!(said("stop").unwrap().contains("Kimi × 1"));
        let pulse = pulse(&fixture.bridge.engine).unwrap();
        assert_eq!((pulse.delegated, pulse.direct_edits), (1, 1));
        event(&fixture, "prompt").unwrap();
        assert_eq!(said("stop"), None, "each request is reported once");
    }

    #[test]
    fn a_repeated_edit_asks_the_user_until_they_agree() {
        let fixture = fixture(true);
        let file = fixture.project.join("a.txt");
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("deny"));
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("ask"));
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("ask"), "no answer yet");
        edit(&fixture, "post-tool-use", &file);
        assert_eq!(edit(&fixture, "pre-tool-use", &file), None);
        start(&fixture);
        assert_eq!(edit(&fixture, "pre-tool-use", &file), None, "a compacted conversation keeps the answer");
    }

    #[test]
    fn edits_the_team_cannot_make_are_never_held() {
        let ready = fixture(true);
        assert_eq!(edit(&ready, "pre-tool-use", &ready.bridge.engine.home.join("notes.txt")), None, "outside an approved project");
        let sibling = ready.project.with_file_name("demo-two").join("a.txt");
        assert_eq!(edit(&ready, "pre-tool-use", &sibling), None);
        let nobody = fixture(false);
        assert_eq!(edit(&nobody, "pre-tool-use", &nobody.project.join("a.txt")), None, "no worker is connected");
        let store = WorkshopStore::new(&ready.bridge.engine.root);
        let mut state = store.load().unwrap();
        state.allow_direct_edits = true;
        store.save(&state).unwrap();
        assert_eq!(edit(&ready, "pre-tool-use", &ready.project.join("a.txt")), None, "switched off in Rules");
        state.allow_direct_edits = false;
        state.team.as_mut().unwrap().primary = Agent::Codex;
        store.save(&state).unwrap();
        assert_eq!(edit(&ready, "pre-tool-use", &ready.project.join("a.txt")), None, "Claude Code is not the primary");
        assert!(respond(&ready.bridge, "pre-tool-use", b"not json").is_none());
    }

    #[test]
    fn a_new_session_is_told_who_is_not_connected() {
        let fixture = fixture(false);
        let reply = start(&fixture).unwrap();
        assert!(reply.pointer("/hookSpecificOutput/additionalContext").unwrap().as_str().unwrap().contains("Not connected: Kimi"));
        assert!(reply["systemMessage"].as_str().unwrap().contains("no worker is ready"), "the user is told too");
        assert!(event(&fixture, "prompt").is_none(), "nobody to hand work to");
        assert!(reply.to_string().len() < 10_000);
    }

    #[test]
    fn the_users_own_settings_and_hooks_are_kept() {
        let fixture = fixture(true);
        let engine = &fixture.bridge.engine;
        let file = engine.home.join(".claude/settings.json");
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        let original = json!({"theme": "dark", "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "mine"}]}]}, "model": "opus"});
        std::fs::write(&file, original.to_string()).unwrap();
        install(engine).unwrap();
        install(engine).unwrap();
        assert!(installed(engine));
        let settings: Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
        assert_eq!(settings["hooks"]["PreToolUse"].as_array().unwrap().len(), 2, "installing twice adds nothing");
        assert_eq!(settings["hooks"]["PreToolUse"][0], original["hooks"]["PreToolUse"][0]);
        assert_eq!(settings.as_object().unwrap().keys().collect::<Vec<_>>(), ["theme", "hooks", "model"]);
        assert!(remove(engine).unwrap());
        assert!(!installed(engine));
        assert_eq!(serde_json::from_slice::<Value>(&std::fs::read(&file).unwrap()).unwrap(), original);
        assert!(!remove(engine).unwrap());
    }

    #[test]
    fn a_settings_file_that_cannot_be_read_is_not_replaced() {
        let fixture = fixture(true);
        let file = fixture.bridge.engine.home.join(".claude/settings.json");
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(&file, "{ // comment\n}").unwrap();
        assert!(install(&fixture.bridge.engine).is_err());
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "{ // comment\n}");
    }

    #[cfg(unix)]
    #[test]
    fn a_linked_settings_file_stays_a_link() {
        let fixture = fixture(true);
        let engine = &fixture.bridge.engine;
        let real = engine.home.join("dotfiles.json");
        std::fs::write(&real, "{}").unwrap();
        std::fs::create_dir_all(engine.home.join(".claude")).unwrap();
        let link = engine.home.join(".claude/settings.json");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        install(engine).unwrap();
        assert!(std::fs::symlink_metadata(&link).unwrap().is_symlink());
        assert!(std::fs::read_to_string(&real).unwrap().contains("pre-tool-use"));
    }
}
