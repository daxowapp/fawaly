//! Finds what keeps the team from working, and repairs what the app may repair
//! without asking: its own tools and launcher, and the connection when the user
//! presses the button. Signing in and entering keys stay with the user.

use crate::claude_hook;
use crate::client_link::{launcher_path, prepare_launcher, ClientLink};
use crate::engine::{same_path, Engine};
use crate::installer;
use crate::model::{Agent, TeamSettings};
use crate::store::{ApiAssistantStore, TeamLinkMarker, WorkshopStore};
use crate::{Error, Result};
use serde::Serialize;
use std::path::Path;
use std::sync::atomic::AtomicBool;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Problem {
    /// An official CLI the team needs is not on this computer, or does not start.
    ToolMissing,
    LauncherMissing,
    NotConnected,
    /// The primary has a team connection that belongs to something else.
    ConnectedElsewhere,
    /// The primary's own settings file cannot be read.
    SettingsUnreadable,
    /// Claude Code is connected but may skip the team.
    DelegationNotEnforced,
    SignInNeeded,
    KeyNeeded,
    KeyUnreadable,
    AssistantPaused,
    NoProject,
}

impl Problem {
    pub fn automatic(self) -> bool {
        matches!(self, Problem::ToolMissing | Problem::LauncherMissing | Problem::NotConnected | Problem::DelegationNotEnforced)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Issue {
    pub problem: Problem,
    pub agent: Option<Agent>,
    pub automatic: bool,
}

impl Issue {
    fn new(problem: Problem, agent: Option<Agent>) -> Self {
        Self { problem, agent, automatic: problem.automatic() }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct Failure {
    pub problem: Problem,
    pub agent: Option<Agent>,
    pub message: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct Repair {
    pub issues: Vec<Issue>,
    pub failures: Vec<Failure>,
}

/// Official CLIs this team runs on, each once. A plan-backed assistant uses Claude Code.
pub fn tools_needed(engine: &Engine, team: &TeamSettings) -> Vec<Agent> {
    let mut needed: Vec<Agent> = std::iter::once(team.primary).chain(team.supporters()).filter_map(|agent| engine.runner(agent)).collect();
    needed.sort();
    needed.dedup();
    needed
}

fn assistant_problem(engine: &Engine, agent: Agent) -> Option<Problem> {
    if engine.is_ready(agent) {
        return None;
    }
    if agent.is_native() {
        return Some(Problem::SignInNeeded);
    }
    let Ok(Some(assistant)) = ApiAssistantStore::new(&engine.root).load(agent) else { return Some(Problem::KeyNeeded) };
    if !assistant.enabled {
        return Some(Problem::AssistantPaused);
    }
    match engine.secrets.get(&assistant.key_account()) {
        Err(_) => Some(Problem::KeyUnreadable),
        Ok(None) => Some(Problem::KeyNeeded),
        // The key is fine, so only the missing tool is in the way.
        Ok(Some(_)) => None,
    }
}

fn connection_problem(link: &ClientLink, primary: Agent) -> Option<Problem> {
    let executable = link.engine.executable(primary)?;
    match link.entry(primary, &executable) {
        Err(_) => Some(Problem::SettingsUnreadable),
        Ok(None) => Some(Problem::NotConnected),
        Ok(Some(entry)) if same_path(Path::new(&entry.command), &launcher_path(&link.engine)) => None,
        // `connect` replaces a dead registration of this app and refuses any other.
        Ok(Some(entry)) if link.is_dead(primary, &entry) => Some(Problem::NotConnected),
        Ok(Some(_)) => Some(Problem::ConnectedElsewhere),
    }
}

/// `works` decides whether an installed CLI starts.
pub fn check_with(link: &ClientLink, works: &dyn Fn(Agent) -> bool) -> Result<Vec<Issue>> {
    let engine = &link.engine;
    let state = WorkshopStore::new(&engine.root).load()?;
    let Some(team) = state.team else { return Ok(Vec::new()) };
    let mut issues: Vec<Issue> = tools_needed(engine, &team).into_iter().filter(|agent| engine.executable(*agent).is_none() || !works(*agent)).map(|agent| Issue::new(Problem::ToolMissing, Some(agent))).collect();
    let connection = connection_problem(link, team.primary);
    if let Some(problem) = connection {
        issues.push(Issue::new(problem, Some(team.primary)));
    } else if !launcher_path(engine).is_file() {
        issues.push(Issue::new(Problem::LauncherMissing, None));
    }
    if team.primary == Agent::Claude && connection.is_none() && !state.allow_direct_edits && !claude_hook::installed(engine) {
        issues.push(Issue::new(Problem::DelegationNotEnforced, Some(Agent::Claude)));
    }
    issues.extend(team.supporters().into_iter().filter_map(|agent| assistant_problem(engine, agent).map(|problem| Issue::new(problem, Some(agent)))));
    if engine.workspaces()?.is_empty() {
        issues.push(Issue::new(Problem::NoProject, None));
    }
    Ok(issues)
}

pub fn check(link: &ClientLink) -> Result<Vec<Issue>> {
    check_with(link, &|agent| installer::works(&link.engine, agent))
}

/// Tries every repair even when one fails. With `tools_only` it stays inside the
/// app's own folder, which is what an unattended repair may touch.
pub fn repair(link: &ClientLink, engine_source: &Path, tools_only: bool, cancel: &AtomicBool, progress: &dyn Fn(&Issue)) -> Result<Repair> {
    let engine = &link.engine;
    let mut failures = Vec::new();
    for issue in check(link)?.into_iter().filter(|issue| issue.problem == Problem::ToolMissing) {
        progress(&issue);
        if let Some(Err(error)) = issue.agent.map(|agent| installer::install(engine, agent, cancel)) {
            let stopped = matches!(error, Error::Cancelled);
            failures.push(Failure { problem: issue.problem, agent: issue.agent, message: error.to_string() });
            if stopped {
                return Ok(Repair { issues: check(link)?, failures });
            }
        }
    }
    // Looked up again, because the connection needs a tool installed just above.
    for issue in check(link)?.into_iter().filter(|issue| issue.automatic && issue.problem != Problem::ToolMissing) {
        if tools_only && issue.problem != Problem::LauncherMissing {
            continue;
        }
        progress(&issue);
        let outcome = match (issue.problem, issue.agent) {
            (Problem::NotConnected, Some(primary)) => link.connect(primary, engine_source).map(|()| {
                let _ = TeamLinkMarker::new(&engine.root).set();
            }),
            (Problem::DelegationNotEnforced, _) => claude_hook::install(engine),
            _ => prepare_launcher(engine, engine_source).map(|_| ()),
        };
        if let Err(error) = outcome {
            failures.push(Failure { problem: issue.problem, agent: issue.agent, message: error.to_string() });
        }
    }
    Ok(Repair { issues: check(link)?, failures })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client_link::SERVER_NAME;
    use crate::model::WorkshopState;
    use crate::paths;
    use crate::process::LoginReply;
    use crate::secrets::MemorySecrets;
    use crate::store::ApiAssistant;
    use serde_json::json;
    use std::sync::Arc;

    fn fixture(workers: Vec<Agent>) -> (tempfile::TempDir, ClientLink) {
        let base = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(base.path()).unwrap().join("home");
        std::fs::create_dir_all(home.join("code/demo")).unwrap();
        let engine = Engine::with(home.join(".local/share/data"), home, Arc::new(MemorySecrets::default()));
        let state = WorkshopState { team: Some(TeamSettings { primary: Agent::Claude, advisor: None, workers }), ..Default::default() };
        WorkshopStore::new(&engine.root).save(&state).unwrap();
        (base, ClientLink { engine, execute: Arc::new(|_, _| Ok(LoginReply::default())), write_codex_timeout: false })
    }

    fn found(link: &ClientLink) -> Vec<(Problem, Option<Agent>)> {
        check_with(link, &|_| true).unwrap().into_iter().map(|issue| (issue.problem, issue.agent)).collect()
    }

    fn install_stub(engine: &Engine, agent: Agent) {
        std::fs::create_dir_all(engine.runtime_dir(agent)).unwrap();
        std::fs::write(engine.runtime_dir(agent).join(paths::exe_name(agent.raw())), "x").unwrap();
    }

    fn register(engine: &Engine, command: &Path) {
        let body = json!({"mcpServers": {SERVER_NAME: {"command": command, "args": ["mcp", "--client", "claude"]}}});
        std::fs::write(engine.home.join(".claude.json"), body.to_string()).unwrap();
    }

    #[test]
    fn every_problem_is_listed_at_once() {
        let (_base, link) = fixture(vec![Agent::Kimi, Agent::Minimax]);
        install_stub(&link.engine, Agent::Claude);
        assert_eq!(
            found(&link),
            [
                (Problem::ToolMissing, Some(Agent::Kimi)),
                (Problem::NotConnected, Some(Agent::Claude)),
                (Problem::SignInNeeded, Some(Agent::Kimi)),
                (Problem::KeyNeeded, Some(Agent::Minimax)),
                (Problem::NoProject, None)
            ]
        );
    }

    #[test]
    fn a_plan_needs_claude_code_even_under_another_primary() {
        let (_base, link) = fixture(vec![Agent::Zai]);
        let assistant = ApiAssistant::subscription_preset(Agent::Zai).unwrap();
        ApiAssistantStore::new(&link.engine.root).save_with_key(link.engine.secrets.as_ref(), assistant, Some("k")).unwrap();
        let team = TeamSettings { primary: Agent::Codex, advisor: None, workers: vec![Agent::Zai] };
        assert_eq!(tools_needed(&link.engine, &team), [Agent::Codex, Agent::Claude]);
        assert!(!found(&link).iter().any(|(problem, _)| *problem == Problem::KeyNeeded), "the key is saved; only the tool is missing");
    }

    #[test]
    fn a_connection_without_the_hooks_is_reported_unless_direct_edits_are_allowed() {
        let (_base, link) = fixture(vec![]);
        let engine = &link.engine;
        install_stub(engine, Agent::Claude);
        engine.allow_workspace(&engine.home.join("code/demo").to_string_lossy()).unwrap();
        let launcher = launcher_path(engine);
        std::fs::create_dir_all(launcher.parent().unwrap()).unwrap();
        std::fs::write(&launcher, "x").unwrap();
        register(engine, &launcher);
        assert_eq!(found(&link), [(Problem::DelegationNotEnforced, Some(Agent::Claude))]);
        claude_hook::install(engine).unwrap();
        assert_eq!(found(&link), []);
        std::fs::remove_file(&launcher).unwrap();
        assert_eq!(found(&link), [(Problem::LauncherMissing, None)]);
    }

    #[test]
    fn a_connection_that_belongs_to_something_else_is_not_repaired() {
        let (base, link) = fixture(vec![]);
        install_stub(&link.engine, Agent::Claude);
        let other = base.path().join("other-tool");
        std::fs::write(&other, "x").unwrap();
        register(&link.engine, &other);
        let issues = check_with(&link, &|_| true).unwrap();
        assert_eq!(issues[0].problem, Problem::ConnectedElsewhere);
        assert!(!issues[0].automatic);
        register(&link.engine, &base.path().join("gone/fawaly-team"));
        assert_eq!(check_with(&link, &|_| true).unwrap()[0].problem, Problem::NotConnected);
    }

    #[test]
    fn nothing_is_wrong_before_a_team_is_chosen() {
        let (_base, link) = fixture(vec![]);
        WorkshopStore::new(&link.engine.root).save(&WorkshopState::default()).unwrap();
        assert_eq!(found(&link), []);
    }
}
