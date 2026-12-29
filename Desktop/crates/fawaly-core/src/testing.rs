//! A made-up team for the tests.

use crate::bridge::{Bridge, ReadyFn, WorkerFn};
use crate::confine::Confinement;
use crate::log::TeamJobLog;
use crate::model::*;
use crate::native::{Assignment, WorkerOutcome};
use crate::secrets::MemorySecrets;
use crate::store::WorkshopStore;
use crate::team_work::DelegateRequest;
use crate::{Engine, Error, Result};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

pub struct Harness {
    _root: tempfile::TempDir,
    pub engine: Engine,
    pub project: PathBuf,
    pub calls: Arc<Mutex<Vec<(Agent, Option<PathBuf>)>>>,
}

impl Harness {
    pub fn new(team: TeamSettings) -> Self {
        let root = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(root.path()).unwrap().join("home");
        let project = home.join("code/demo");
        std::fs::create_dir_all(&project).unwrap();
        let engine = Engine::with(home.join(".local/share/data"), home, Arc::new(MemorySecrets::default()));
        engine.allow_workspace(&project.to_string_lossy()).unwrap();
        let state = WorkshopState { team: Some(team), advisors: AdvisorSettings { mode: AdvisorMode::Important, ..Default::default() }, ..Default::default() };
        WorkshopStore::new(&engine.root).save(&state).unwrap();
        Self { _root: root, engine, project, calls: Arc::new(Mutex::new(Vec::new())) }
    }

    pub fn bridge(&self, primary: Agent, unavailable: &[Agent]) -> Bridge {
        let calls = self.calls.clone();
        let worker: WorkerFn = Arc::new(move |agent, task| {
            calls.lock().unwrap().push((agent, task.workspace.clone()));
            Ok(WorkerOutcome { answer: Ok("finished".to_string()), confinement: Confinement::AppEnforced, git_changes: vec![], git_scan_incomplete: false })
        });
        let unavailable = unavailable.to_vec();
        let ready: ReadyFn = Arc::new(move |agent| !unavailable.contains(&agent));
        Bridge::with_doubles(self.engine.clone(), Some(primary), worker, ready)
    }

    /// A worker that runs, changes .git and then ends with `error`.
    pub fn failing_bridge(&self, error: fn() -> Error) -> Bridge {
        let worker: WorkerFn = Arc::new(move |_, _| {
            Ok(WorkerOutcome { answer: Err(error()), confinement: Confinement::LandlockGitMonitored, git_changes: vec!["added .git/hooks/pre-commit".to_string()], git_scan_incomplete: false })
        });
        Bridge::with_doubles(self.engine.clone(), Some(Agent::Claude), worker, Arc::new(|_| true))
    }

    pub fn with_worker(&self, worker: impl Fn(Agent, &Assignment) -> Result<WorkerOutcome> + Send + Sync + 'static) -> Bridge {
        Bridge::with_doubles(self.engine.clone(), Some(Agent::Claude), Arc::new(worker), Arc::new(|_| true))
    }

    pub fn change(&self, change: impl FnOnce(&mut WorkshopState)) {
        let store = WorkshopStore::new(&self.engine.root);
        let mut state = store.load().unwrap();
        change(&mut state);
        store.save(&state).unwrap();
    }

    pub fn last_job(&self) -> TeamJob {
        TeamJobLog::new(&self.engine.root).recent(1).unwrap().remove(0)
    }

    pub fn delegate<'a>(&'a self, brief: &'a str) -> DelegateRequest<'a> {
        DelegateRequest { brief, cwd: self.project.to_str(), title: Some("Demo"), ..Default::default() }
    }
}

pub fn answered(answer: Result<&str>) -> Result<WorkerOutcome> {
    Ok(WorkerOutcome { answer: answer.map(str::to_string), confinement: Confinement::AppEnforced, git_changes: vec![], git_scan_incomplete: false })
}

pub fn team() -> TeamSettings {
    TeamSettings { primary: Agent::Claude, advisor: Some(Agent::Codex), workers: vec![Agent::Kimi, Agent::Deepseek], designer: None }
}
