//! Finds what keeps the team from working, and repairs what the app may repair
//! without asking: its own tools and launcher, and the connection when the user
//! presses the button. Signing in and entering keys stay with the user.

use crate::bridge::{Bridge, Standing};
use crate::client_link::{launcher_path, prepare_launcher, Access, ClientLink, LinkState};
use crate::engine::Engine;
use crate::first_task;
use crate::installer;
use crate::log::{ConsultLog, TeamJobLog};
use crate::model::{Agent, TeamSettings};
use crate::store::{ApiAssistant, ApiAssistantStore, TeamLinkMarker, WorkshopStore};
use crate::{Error, Result};
use chrono::Utc;
use serde::Serialize;
use std::path::Path;
use std::sync::atomic::AtomicBool;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Problem {
    NoTeam,
    /// An official CLI the team needs is not on this computer, or does not start.
    ToolMissing,
    LauncherMissing,
    NotConnected,
    /// The primary has a team connection that belongs to something else.
    ConnectedElsewhere,
    /// The primary's own settings file cannot be read.
    SettingsUnreadable,
    /// The primary is connected but may skip the team.
    DelegationNotEnforced,
    /// The primary has the team's hooks, and runs them once the user has approved them.
    HooksNeedApproval,
    /// A program this app does not know has not opened the team's connection yet.
    AddToTool,
    SignInNeeded,
    KeyNeeded,
    KeyUnreadable,
    AssistantPaused,
    NoProject,
    /// The team has nobody to hand work to.
    NoWorkers,
    /// Each worker is paused, out of requests or waiting for paid use.
    NoReadyWorker,
    /// The user does not have the agent they chose to talk to.
    PrimaryMissing,
    /// The primary's own command is signed out.
    PrimarySignedOut,
    /// It bills per use, which the user has not allowed.
    PaidUse,
    /// It bills per use although its service has a subscription the app can use.
    PlanAvailable,
    /// The daily limit the user set for it.
    LimitReached,
    /// A plan or a rate limit of the service. It rests and comes back by itself.
    PlanLimit,
    /// Every worker bills per use, and the user has not allowed that, so none takes work.
    PaidTeam,
    /// A task runs past the time its worker was given.
    TaskStuck,
    /// Its latest tasks failed, one after the other.
    Failing,
}

impl Problem {
    pub fn automatic(self) -> bool {
        matches!(self, Problem::ToolMissing | Problem::LauncherMissing | Problem::NotConnected | Problem::DelegationNotEnforced)
    }

    /// Worth telling, but the team works without it.
    pub fn advisory(self) -> bool {
        use Problem::*;
        matches!(self, AssistantPaused | PaidUse | PlanAvailable | LimitReached | PlanLimit | TaskStuck | Failing)
    }

    /// Something waits until the user settles it. The rest is only worth knowing.
    pub fn needs_user(self) -> bool {
        use Problem::*;
        !matches!(self, AssistantPaused | PlanAvailable | PlanLimit | Failing)
    }

    /// Keeps a tool or an assistant from starting at all, which explains a team that
    /// cannot take work.
    fn explains_idle_team(self) -> bool {
        use Problem::*;
        matches!(self, ToolMissing | PrimaryMissing | NoWorkers | SignInNeeded | KeyNeeded | KeyUnreadable)
    }

    pub fn name(self) -> String {
        serde_json::to_value(self).ok().and_then(|name| name.as_str().map(str::to_string)).unwrap_or_default()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Issue {
    pub problem: Problem,
    pub agent: Option<Agent>,
    pub automatic: bool,
    pub advisory: bool,
    pub needs_user: bool,
}

impl Issue {
    fn new(problem: Problem, agent: Option<Agent>) -> Self {
        Self { problem, agent, automatic: problem.automatic(), advisory: problem.advisory(), needs_user: problem.needs_user() }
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
    let mut needed: Vec<Agent> = std::iter::once(team.primary).filter(|primary| !primary.is_lead_only()).chain(team.supporters()).filter_map(|agent| engine.runner(agent)).collect();
    needed.sort();
    needed.dedup();
    needed
}

/// What keeps an assistant from starting any task.
pub fn assistant_problem(engine: &Engine, agent: Agent) -> Option<Problem> {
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

/// `works` decides whether an installed CLI starts.
pub fn check_with(link: &ClientLink, works: &dyn Fn(Agent) -> bool) -> Result<Vec<Issue>> {
    let engine = &link.engine;
    let state = WorkshopStore::new(&engine.root).load()?;
    let Some(team) = state.team.clone() else { return Ok(vec![Issue::new(Problem::NoTeam, None)]) };
    let mut issues = Vec::new();
    let primary = Some(team.primary);
    if team.workers.is_empty() {
        issues.push(Issue::new(Problem::NoWorkers, None));
    }
    let access = link.access(team.primary);
    match access {
        Access::Missing => issues.push(Issue::new(Problem::PrimaryMissing, primary)),
        Access::SignedOut if !state.uses_desktop_primary => issues.push(Issue::new(Problem::PrimarySignedOut, primary)),
        _ => {}
    }
    issues.extend(tools_needed(engine, &team).into_iter().filter(|agent| engine.executable(*agent).is_none() || !works(*agent)).map(|agent| Issue::new(Problem::ToolMissing, Some(agent))));
    // Nothing can be connected to a program that is not there.
    if if team.primary.is_lead_only() { access != Access::Missing } else { engine.executable(team.primary).is_some() } {
        match link.state(team.primary) {
            LinkState::Missing => issues.push(Issue::new(if team.primary == Agent::Other { Problem::AddToTool } else { Problem::NotConnected }, primary)),
            LinkState::ConnectedElsewhere => issues.push(Issue::new(Problem::ConnectedElsewhere, primary)),
            LinkState::Unreadable => issues.push(Issue::new(Problem::SettingsUnreadable, primary)),
            LinkState::Connected => {
                if !launcher_path(engine).is_file() {
                    issues.push(Issue::new(Problem::LauncherMissing, None));
                }
                if team.primary.takes_delegation_rules() && !state.allow_direct_edits {
                    if !link.enforces(team.primary) {
                        issues.push(Issue::new(Problem::DelegationNotEnforced, primary));
                    } else if link.awaits_approval(team.primary) {
                        issues.push(Issue::new(Problem::HooksNeedApproval, primary));
                    }
                }
            }
        }
    }
    issues.extend(team.supporters().into_iter().filter_map(|agent| assistant_problem(engine, agent).map(|problem| Issue::new(problem, Some(agent)))));
    // The advisor is not held back by its billing, and neither is a worker the user allowed.
    let paid = |agent: Agent| ApiAssistant::plan(agent).is_some() && engine.is_ready(agent) && engine.billing(agent) == "provider_account" && !engine.waits_for_paid_approval(agent, &state);
    issues.extend(team.supporters().into_iter().filter(|agent| paid(*agent)).map(|agent| Issue::new(Problem::PlanAvailable, Some(agent))));

    let bridge = Bridge::new(engine.clone(), primary);
    let (mut notes, mut ready) = (Vec::new(), false);
    for agent in team.task_takers() {
        let problem = match bridge.standing(agent, &state)? {
            Standing::PayPerUse if engine.is_set_aside(agent, &state) => continue,
            Standing::PayPerUse => Problem::PaidUse,
            Standing::LimitReached => Problem::LimitReached,
            Standing::Resting => Problem::PlanLimit,
            Standing::Ready => {
                ready |= team.workers.contains(&agent);
                continue;
            }
            Standing::NotConnected => continue,
        };
        notes.push(Issue::new(problem, Some(agent)));
    }
    if !team.workers.is_empty() {
        if team.workers.iter().all(|agent| engine.waits_for_paid_approval(*agent, &state)) {
            issues.push(Issue::new(Problem::PaidTeam, None));
        } else if !ready && !issues.iter().any(|issue| issue.problem.explains_idle_team()) {
            issues.push(Issue::new(Problem::NoReadyWorker, None));
        }
    }
    issues.extend(notes);
    // The practice folder is no project of the user's.
    let practice = first_task::folder(engine);
    let practice = dunce::canonicalize(&practice).unwrap_or(practice);
    if engine.workspaces()?.iter().all(|project| Path::new(project) == practice) {
        issues.push(Issue::new(Problem::NoProject, None));
    }
    let jobs = TeamJobLog::new(&engine.root).recent(200)?;
    let consults = ConsultLog::new(&engine.root).recent(50).unwrap_or_default();
    let now = Utc::now();
    for agent in team.supporters() {
        if issues.iter().any(|issue| issue.agent == Some(agent)) || engine.last_cooldown(agent).is_some_and(|rest| rest.refused()) {
            continue;
        }
        let answered = state.tested_assistants.get(agent.raw()).copied().max(ConsultLog::last_answer(agent, &consults));
        if TeamJobLog::keeps_failing(agent, &jobs, answered, now) {
            issues.push(Issue::new(Problem::Failing, Some(agent)));
        }
    }
    issues.extend(Agent::ALL.into_iter().filter(|agent| jobs.iter().any(|job| job.worker == *agent && job.is_stuck(now))).map(|agent| Issue::new(Problem::TaskStuck, Some(agent))));
    Ok(issues)
}

pub fn check(link: &ClientLink) -> Result<Vec<Issue>> {
    check_with(link, &|agent| installer::works(&link.engine, agent))
}

/// Tries every repair even when one fails. `unattended` is the repair at launch: it
/// installs the app's own tools and keeps a connection the user already made working.
pub fn repair(link: &ClientLink, engine_source: &Path, unattended: bool, cancel: &AtomicBool, progress: &dyn Fn(&Issue)) -> Result<Repair> {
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
        if unattended && issue.problem == Problem::NotConnected {
            continue;
        }
        progress(&issue);
        let outcome = match (issue.problem, issue.agent) {
            (Problem::NotConnected, Some(primary)) => link.connect(primary, engine_source).map(|()| {
                let _ = TeamLinkMarker::new(&engine.root).set();
            }),
            (Problem::DelegationNotEnforced, Some(primary)) => link.install_rules(primary),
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
        // The user has used Claude Code here before.
        std::fs::create_dir_all(home.join(".claude/projects")).unwrap();
        let engine = Engine::with(home.join(".local/share/data"), home, Arc::new(MemorySecrets::default()));
        let state = WorkshopState { team: Some(TeamSettings { primary: Agent::Claude, advisor: None, workers, designer: None }), ..Default::default() };
        WorkshopStore::new(&engine.root).save(&state).unwrap();
        (base, ClientLink { engine, execute: Arc::new(|_, _| Ok(LoginReply::default())), ask_codex: false })
    }

    fn found(link: &ClientLink) -> Vec<(Problem, Option<Agent>)> {
        check_with(link, &|_| true).unwrap().into_iter().filter(|issue| !matches!(issue.problem, Problem::NoWorkers | Problem::NoReadyWorker)).map(|issue| (issue.problem, issue.agent)).collect()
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
        let team = TeamSettings { primary: Agent::Codex, advisor: None, workers: vec![Agent::Zai], designer: None };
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
        link.install_rules(Agent::Claude).unwrap();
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
        assert!(issues.contains(&Issue::new(Problem::ConnectedElsewhere, Some(Agent::Claude))));
        register(&link.engine, &base.path().join("gone/fawaly-team"));
        assert_eq!(found(&link)[0].0, Problem::NotConnected);
    }

    #[test]
    fn a_team_without_workers_or_a_usable_primary_is_reported() {
        let (_base, mut link) = fixture(vec![]);
        let problems = |link: &ClientLink| -> Vec<Problem> { check_with(link, &|_| true).unwrap().into_iter().map(|issue| issue.problem).collect() };
        assert!(problems(&link).contains(&Problem::NoWorkers));
        assert!(!problems(&link).contains(&Problem::PrimaryMissing), "past sessions show that the user has it");
        let own = link.engine.home.join(".local/bin").join(paths::exe_name("claude"));
        std::fs::create_dir_all(own.parent().unwrap()).unwrap();
        std::fs::write(&own, "x").unwrap();
        for (output, signed_out) in [(r#"{"loggedIn":false}"#, true), (r#"{"loggedIn":true}"#, false), ("unexpected", false)] {
            link.execute = Arc::new(move |_, _| Ok(LoginReply { output: output.into(), ..Default::default() }));
            assert_eq!(problems(&link).contains(&Problem::PrimarySignedOut), signed_out, "{output}");
        }
    }

    #[test]
    fn a_team_is_all_that_is_missing_before_one_is_chosen() {
        let (_base, link) = fixture(vec![]);
        WorkshopStore::new(&link.engine.root).save(&WorkshopState::default()).unwrap();
        assert_eq!(found(&link), [(Problem::NoTeam, None)]);
    }

    fn metered(engine: &Engine, agent: Agent, limit: u32) {
        let assistant = ApiAssistant { daily_request_limit: limit, enabled: true, ..ApiAssistant::preset(agent) };
        ApiAssistantStore::new(&engine.root).save_with_key(engine.secrets.as_ref(), assistant, Some("k")).unwrap();
    }

    fn change(link: &ClientLink, change: impl FnOnce(&mut WorkshopState)) {
        let store = WorkshopStore::new(&link.engine.root);
        let mut state = store.load().unwrap();
        change(&mut state);
        store.save(&state).unwrap();
    }

    #[test]
    fn a_team_that_bills_per_use_waits_for_the_users_yes() {
        let (_base, link) = fixture(vec![Agent::Deepseek]);
        metered(&link.engine, Agent::Deepseek, 5);
        assert!(found(&link).contains(&(Problem::PaidTeam, None)));
        assert!(found(&link).contains(&(Problem::PaidUse, Some(Agent::Deepseek))));
        change(&link, |state| state.allow_paid_workers = Some(true));
        let now = found(&link);
        assert!(!now.iter().any(|(problem, _)| matches!(problem, Problem::PaidTeam | Problem::PaidUse)), "{now:?}");
    }

    #[test]
    fn a_worker_whose_tasks_keep_failing_or_never_end_is_reported() {
        let (_base, link) = fixture(vec![Agent::Deepseek]);
        metered(&link.engine, Agent::Deepseek, 5);
        change(&link, |state| state.allow_paid_workers = Some(true));
        let log = TeamJobLog::new(&link.engine.root);
        for _ in 0..3 {
            log.save(&crate::model::TeamJob { status: "failed".into(), finished: Some(Utc::now()), ..crate::model::TeamJob::new(Some(Agent::Claude), Agent::Deepseek, "t") }).unwrap();
        }
        assert!(found(&link).contains(&(Problem::Failing, Some(Agent::Deepseek))));
        change(&link, |state| {
            state.tested_assistants.insert("deepseek".into(), Utc::now());
        });
        assert!(!found(&link).contains(&(Problem::Failing, Some(Agent::Deepseek))), "it has answered since");
        log.save(&crate::model::TeamJob { started: Utc::now() - chrono::Duration::hours(3), timeout: Some(60), ..crate::model::TeamJob::new(Some(Agent::Claude), Agent::Deepseek, "t") }).unwrap();
        assert!(found(&link).contains(&(Problem::TaskStuck, Some(Agent::Deepseek))));
    }

    #[test]
    fn an_editor_needs_no_tool_of_its_own() {
        let (_base, link) = fixture(vec![]);
        change(&link, |state| state.team.as_mut().unwrap().primary = Agent::Other);
        assert_eq!(found(&link), [(Problem::AddToTool, Some(Agent::Other)), (Problem::NoProject, None)]);
        std::fs::create_dir_all(link.engine.home.join(if cfg!(windows) { "AppData/Roaming/Zed" } else { ".config/zed" })).unwrap();
        change(&link, |state| state.team.as_mut().unwrap().primary = Agent::Zed);
        assert_eq!(found(&link), [(Problem::NotConnected, Some(Agent::Zed)), (Problem::NoProject, None)]);
    }
}
