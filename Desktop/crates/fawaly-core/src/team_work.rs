//! Gives work to the user's team. A worker that reaches a limit, fails or runs out of time
//! rests, and its task goes to the next one in the user's order without asking.

use crate::bridge::{Bridge, Selection, Standing};
use crate::changes::{Changes, Inventory, LISTED};
use crate::checkpoints::{owns, Checkpoints};
use crate::confine;
use crate::log::TeamJobLog;
use crate::model::*;
use crate::native::Assignment;
use crate::task_notes::{self, TaskNote};
use crate::{design, Error, Result};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, RecvTimeoutError};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use uuid::Uuid;

/// A worker that had a task and could not finish it, and why.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Handover {
    pub provider: String,
    pub reason: String,
}

impl Handover {
    pub fn text(&self) -> String {
        let name = Agent::from_provider(&self.provider).map_or_else(|| self.provider.clone(), |agent| agent.label().to_string());
        format!("{name}: {}", self.reason)
    }
}

/// One bounded task, whoever ends up doing it.
#[derive(Clone, Default)]
pub struct WorkOrder {
    pub brief: String,
    pub title: String,
    pub kind: Option<String>,
    pub workspace: Option<PathBuf>,
    pub timeout: u64,
    pub part: Option<JobPart>,
    /// What this task alone may change, while other workers use the same project. None
    /// when it has the project to itself.
    pub files: Option<Vec<String>>,
    /// Whoever hands this out holds the project for all of its workers.
    pub project_held: bool,

    /// The workers that had it before, the last one's record, and what they left half done.
    pub handovers: Vec<Handover>,
    pub tried: BTreeSet<Agent>,
    pub attempts: BTreeMap<Agent, u32>,
    pub touched: Vec<String>,
    pub job: Option<TeamJob>,
    /// It was under way when the app, the computer or its worker was closed.
    pub interrupted: bool,
    /// The user sent it from the app, so there is no primary to review it.
    pub by_user: bool,
}

impl WorkOrder {
    pub fn is_design(&self) -> bool {
        self.kind.as_deref() == Some("design")
    }

    fn prompt(&self, by_designer: bool) -> String {
        let mut text = format!("{}{}", if by_designer { design::BRIEF } else { "" }, self.brief);
        if let Some(files) = &self.files {
            text += "\n\nOther workers are changing other files of this project at the same time. ";
            text += &if files.is_empty() {
                "Change no project file. Your answer is the whole result.".to_string()
            } else {
                format!("Change only these paths, relative to the project: {}. Expect the rest to change while you work.", files.join(", "))
            };
        }
        if !self.handovers.is_empty() {
            text += "\n\nAnother worker started this task and stopped before finishing it.";
            text += &if self.touched.is_empty() {
                " It left no changed files.".to_string()
            } else {
                format!(" These files may be half done: {}. Check them first and keep what is right.", self.touched.iter().take(50).cloned().collect::<Vec<_>>().join(", "))
            };
            text += " Complete the whole task.";
        } else if self.interrupted {
            text += "\n\nThis task was started before and interrupted. Some of its files may be half done or already finished. Check them first, keep what is right and complete the rest.";
        }
        text
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DelegateResult {
    pub status: String,
    pub provider: String,
    pub model: String,
    pub final_message: String,
    pub review_required: bool,
    /// What changed on disk while the worker ran. None when it is not known.
    pub changed_files: Option<Vec<String>>,
    pub changed_file_count: Option<usize>,
    pub schema: &'static str,
    pub job_id: Uuid,
    pub billing: &'static str,
    pub confinement: Option<String>,
    pub git_changes: Vec<String>,
    pub git_scan_incomplete: bool,
    /// What the primary still has to do for the user's team rules, if anything.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_step: Option<String>,
    /// Workers that had the task first and could not finish it.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub handed_over_by: Vec<Handover>,
}

pub enum Outcome {
    Done(DelegateResult),
    Stopped(DelegateResult),
    Unfinished(DelegateResult, Error),
}

#[derive(Default)]
pub struct DelegateRequest<'a> {
    pub brief: &'a str,
    pub cwd: Option<&'a str>,
    pub provider: Option<&'a str>,
    pub timeout: Option<u64>,
    pub kind: Option<&'a str>,
    pub title: Option<&'a str>,
    /// The user sent it from the app.
    pub by_user: bool,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BatchPart {
    pub brief: String,
    pub title: Option<String>,
    pub kind: Option<String>,
    pub files: Option<Vec<String>>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PartReport {
    pub number: usize,
    pub title: String,
    /// completed, needs_handoff (its worker is done, review the files), cancelled or unfinished.
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    pub final_message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub changed_files: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub job_id: Option<Uuid>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub handed_over_by: Vec<Handover>,
}

impl PartReport {
    fn is_finished(&self) -> bool {
        ["completed", "needs_handoff"].contains(&self.status.as_str())
    }

    fn take(&mut self, result: DelegateResult) {
        self.status = result.status;
        self.provider = Some(result.provider);
        self.model = Some(result.model);
        self.final_message = result.final_message;
        self.changed_files = result.changed_files;
        self.job_id = Some(result.job_id);
        self.handed_over_by = result.handed_over_by;
    }
}

/// What came of a request that was split between workers.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchResult {
    pub batch_id: Uuid,
    /// complete only when a worker finished every part.
    pub status: &'static str,
    pub finished: usize,
    pub parts: Vec<PartReport>,
    /// Changes in the project that belong to no part.
    pub unexpected_changes: Vec<String>,
    pub git_changes: Vec<String>,
    pub git_scan_incomplete: bool,
    pub next_step: String,
    pub schema: &'static str,
}

/// Follows the jobs of one request, so that it can be ended as a whole.
#[derive(Default)]
pub struct Control {
    cancelled: AtomicBool,
    jobs: Mutex<HashSet<Uuid>>,
}

impl Control {
    /// Ends the workers of this request and hands out nothing more of it.
    pub fn cancel(&self, engine: &crate::Engine) {
        self.cancelled.store(true, Ordering::SeqCst);
        for job in self.jobs.lock().unwrap().iter() {
            let _ = engine.stop_now(*job);
        }
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst) || crate::process::CANCELLED.load(Ordering::SeqCst)
    }

    pub fn jobs(&self) -> Vec<Uuid> {
        self.jobs.lock().unwrap().iter().copied().collect()
    }

    fn started(&self, job: Uuid, engine: &crate::Engine) {
        self.jobs.lock().unwrap().insert(job);
        if self.cancelled.load(Ordering::SeqCst) {
            let _ = engine.stop_now(job);
        }
    }

    fn ended(&self, job: Uuid) {
        self.jobs.lock().unwrap().remove(&job);
    }
}

enum Choice {
    Worker(Agent),
    Wait,
    Nobody(String),
}

pub const BATCH_SIZE: std::ops::RangeInclusive<usize> = 2..=20;
/// The clients stop waiting for a tool after an hour.
const LONGEST_REQUEST: Duration = Duration::from_secs(3600);
/// A worker that is back this soon is worth waiting for when nobody else is left.
const SHORT_WAIT: i64 = 360;
/// Less than this is not enough to start anything.
const LAST_START: Duration = Duration::from_secs(60);
const LOOK_AGAIN: Duration = Duration::from_secs(if cfg!(test) { 0 } else { 2 });

pub fn short_title(title: Option<&str>, brief: &str) -> Result<String> {
    let title = title.map(str::trim).unwrap_or_default();
    if title.len() > 240 || title.contains(['\n', '\r']) {
        return Err(Error::invalid("Use a short, single-line task title."));
    }
    Ok(if title.is_empty() { brief.chars().take(180).collect() } else { title.to_string() })
}

/// The paths each part may change, relative to the project. No path belongs to two parts,
/// unless they run one after the other and may share one.
pub fn scopes(parts: &[BatchPart], workspace: Option<&Path>, shared: bool) -> Result<Vec<Vec<String>>> {
    let Some(workspace) = workspace else {
        if parts.iter().any(|part| part.files.as_ref().is_some_and(|files| !files.is_empty())) {
            return Err(Error::invalid("Pass cwd when a part may change files."));
        }
        return Ok(vec![Vec::new(); parts.len()]);
    };
    let plain = |path: &str| if cfg!(windows) { path.replace('\\', "/") } else { path.to_string() };
    let root = format!("{}/", plain(&workspace.to_string_lossy()));
    let relative = |file: &String| {
        let path = plain(file);
        let inside = path.get(..root.len()).is_some_and(|start| if cfg!(windows) { start.eq_ignore_ascii_case(&root) } else { start == root });
        let mut path = if inside { &path[root.len()..] } else { path.as_str() };
        while let Some(rest) = path.strip_prefix("./") {
            path = rest;
        }
        let path = path.trim_end_matches('/');
        let odd = path.is_empty() || path.contains(['*', '\n', '\r']) || (cfg!(windows) && path.contains(':')) || path.split('/').any(|step| ["", ".", "..", ".git"].contains(&step));
        if odd { Err(Error::invalid(format!("Use file or folder paths inside the project for files, without wildcards: {file}"))) } else { Ok(path.to_string()) }
    };
    let scopes = parts.iter().map(|part| part.files.iter().flatten().map(relative).collect()).collect::<Result<Vec<Vec<String>>>>()?;
    if shared {
        return Ok(scopes);
    }
    let clash = |one: usize, other: usize, path: &str| Error::invalid(format!("Parts {} and {} would both change {path}. Give each file to one part.", one.min(other) + 1, one.max(other) + 1));
    // Many file systems do not tell upper and lower case apart.
    let mut owners: HashMap<String, usize> = HashMap::new();
    let places = || scopes.iter().enumerate().flat_map(|(index, scope)| scope.iter().map(move |path| (index, path)));
    for (index, path) in places() {
        let owner = *owners.entry(path.to_lowercase()).or_insert(index);
        if owner != index {
            return Err(clash(index, owner, path));
        }
    }
    for (index, path) in places() {
        let lower = path.to_lowercase();
        for (end, _) in lower.match_indices('/') {
            if let Some(owner) = owners.get(&lower[..end]).filter(|owner| **owner != index) {
                return Err(clash(index, *owner, path));
            }
        }
    }
    Ok(scopes)
}

impl Bridge {
    pub(crate) fn seconds(&self, timeout: Option<u64>, state: &WorkshopState) -> Result<u64> {
        let seconds = timeout.unwrap_or_else(|| state.delegation_policy.clone().unwrap_or_default().timeout_seconds);
        if (1..=3600).contains(&seconds) { Ok(seconds) } else { Err(Error::invalid("Invalid worker timeout.")) }
    }

    pub fn delegate(&self, request: DelegateRequest<'_>) -> Result<DelegateResult> {
        self.delegate_controlled(request, &Control::default())
    }

    // One task

    pub fn delegate_controlled(&self, request: DelegateRequest<'_>, control: &Control) -> Result<DelegateResult> {
        // Held across every save, so removing the data cannot be followed by a job
        // record that recreates the folder, whichever kind of worker runs.
        let _access = self.engine.lock_worker_access()?;
        let state = self.state()?;
        if !request.by_user {
            self.require_consultation(&state, request.cwd.is_some())?;
        }
        let limit = self.seconds(request.timeout, &state)?;
        let deadline = Instant::now() + LONGEST_REQUEST;
        self.settle_rests();
        let kind = known_kind(request.kind);
        let mut agent = self.select(&Selection { pinned: request.provider, kind, for_project: request.cwd.is_some(), ..Default::default() })?;
        let mut order = WorkOrder {
            brief: request.brief.to_string(),
            title: short_title(request.title, request.brief)?,
            kind: kind.map(str::to_string),
            workspace: request.cwd.map(|path| self.engine.approved_workspace(path)).transpose()?,
            by_user: request.by_user,
            ..Default::default()
        };
        loop {
            order.timeout = limit.min(deadline.saturating_duration_since(Instant::now()).as_secs().max(1));
            let (mut result, error) = match self.attempt(&mut order, agent, control)? {
                Outcome::Done(result) | Outcome::Stopped(result) => return Ok(result),
                Outcome::Unfinished(result, error) => (result, error),
            };
            let why = match self.successor(&order, &state, deadline, control) {
                Ok(next) => {
                    agent = next;
                    continue;
                }
                Err(why) => why,
            };
            let message = self.explain(&order, &error, &why, &state);
            if !result.review_required {
                // Nothing was changed, so there is no result to look at.
                return Err(if error.is_busy() { Error::busy(message) } else { Error::invalid(message) });
            }
            result.final_message = format!("{message} Review the workspace for partial edits.");
            return Ok(result);
        }
    }

    /// Gives the user's notes to the worker who wrote the changes, or to the next one when
    /// that worker cannot take a task now. The user asked for it, so no advisor is needed first.
    pub fn delegate_notes(&self, notes: &[TaskNote], job: &TeamJob, project: &str) -> Result<DelegateResult> {
        let brief = task_notes::brief(notes, &job.title);
        let title: String = format!("Notes: {}", job.title).chars().take(110).collect();
        let kind = job.kind.as_deref();
        let provider = self.select(&Selection { pinned: Some(job.worker.raw()), kind, for_project: true, ..Default::default() }).ok();
        let provider = provider.filter(|agent| !self.engine.is_resting(*agent)).map(Agent::provider_id);
        self.delegate(DelegateRequest { brief: &brief, cwd: Some(project), provider: provider.as_deref(), kind, title: Some(&title), by_user: true, ..Default::default() })
    }

    // Several at once

    /// Runs the parts of one request on as many workers as are free. A part whose worker
    /// reaches a limit or fails goes to the others, and they keep working meanwhile.
    pub fn delegate_batch(&self, parts: &[BatchPart], cwd: Option<&str>, timeout: Option<u64>, in_order: bool, control: &Control) -> Result<BatchResult> {
        if !BATCH_SIZE.contains(&parts.len()) {
            return Err(Error::invalid("Split the work into 2 to 20 parts, or use delegate for one task."));
        }
        let _access = self.engine.lock_worker_access()?;
        let state = self.state()?;
        self.require_consultation(&state, cwd.is_some())?;
        let limit = self.seconds(timeout, &state)?;
        let deadline = Instant::now() + LONGEST_REQUEST;
        let left = || deadline.saturating_duration_since(Instant::now());
        let workspace = cwd.map(|path| self.engine.approved_workspace(path)).transpose()?;
        let batch = Uuid::new_v4();
        let mut orders = Vec::new();
        for (index, (part, files)) in parts.iter().zip(scopes(parts, workspace.as_deref(), false)?).enumerate() {
            orders.push(WorkOrder {
                brief: part.brief.clone(),
                title: short_title(part.title.as_deref(), &part.brief)?,
                kind: known_kind(part.kind.as_deref()).map(str::to_string),
                workspace: workspace.clone(),
                timeout: limit,
                part: Some(JobPart { batch, number: index + 1, of: parts.len() }),
                files: workspace.is_some().then_some(files),
                project_held: workspace.is_some(),
                ..Default::default()
            });
        }
        self.settle_rests();
        // The primary and the team are checked before anything starts.
        if let Choice::Nobody(_) = self.choose(&orders[0], &state, &BTreeSet::new()) {
            self.select(&Selection { kind: orders[0].kind.as_deref(), for_project: cwd.is_some(), ..Default::default() })?;
        }
        let _project = workspace.as_deref().map(|path| self.engine.lock_project(path)).transpose()?;
        let before = workspace.as_deref().and_then(Inventory::read);
        let git_before = workspace.as_deref().map(confine::git_manifest);
        let together = if in_order || state.delegation_policy.as_ref().is_some_and(|policy| policy.one_at_a_time) { 1 } else { parts.len() };
        let mut report: Vec<PartReport> = orders
            .iter()
            .enumerate()
            .map(|(index, order)| PartReport {
                number: index + 1,
                title: order.title.clone(),
                status: "unfinished".to_string(),
                provider: None,
                model: None,
                final_message: "Not started.".to_string(),
                changed_files: None,
                job_id: None,
                handed_over_by: Vec::new(),
            })
            .collect();
        std::thread::scope(|threads| {
            let (send, ended) = channel::<(usize, WorkOrder, Result<Outcome>)>();
            let mut waiting: Vec<usize> = (0..orders.len()).collect();
            let mut running: BTreeMap<usize, Agent> = BTreeMap::new();
            while !waiting.is_empty() || !running.is_empty() {
                if control.is_cancelled() {
                    waiting.clear();
                }
                // In order, nothing can follow a part that will not be finished.
                if in_order && running.is_empty() && report.iter().enumerate().any(|(index, part)| !part.is_finished() && !waiting.contains(&index)) {
                    break;
                }
                for index in waiting.clone() {
                    // In order, a part may need what the one before it made.
                    if running.len() >= together || (in_order && Some(&index) != waiting.first()) {
                        break;
                    }
                    if left() <= LAST_START {
                        waiting.retain(|other| *other != index);
                        report[index].final_message = "The hour for this request ran out.".to_string();
                        continue;
                    }
                    match self.choose(&orders[index], &state, &running.values().copied().collect()) {
                        Choice::Wait => {}
                        Choice::Nobody(why) => {
                            waiting.retain(|other| *other != index);
                            report[index].final_message = why;
                        }
                        Choice::Worker(agent) => {
                            waiting.retain(|other| *other != index);
                            running.insert(index, agent);
                            let mut order = orders[index].clone();
                            order.timeout = limit.min(left().as_secs().max(1));
                            let send = send.clone();
                            threads.spawn(move || {
                                let outcome = self.attempt_safely(&mut order, agent, control);
                                let _ = send.send((index, order, outcome));
                            });
                        }
                    }
                }
                if running.is_empty() && waiting.is_empty() {
                    break;
                }
                // Someone may come back from a rest, or from another conversation's task.
                let (index, order, outcome) = match ended.recv_timeout(LOOK_AGAIN.max(Duration::from_millis(20))) {
                    Ok(event) => event,
                    Err(RecvTimeoutError::Timeout) => continue,
                    Err(RecvTimeoutError::Disconnected) => break,
                };
                running.remove(&index);
                orders[index] = order;
                match outcome {
                    Ok(Outcome::Done(result)) => report[index].take(result),
                    Ok(Outcome::Stopped(result)) => {
                        report[index].take(result);
                        report[index].status = "cancelled".to_string();
                    }
                    Ok(Outcome::Unfinished(result, error)) => {
                        report[index].take(result);
                        report[index].status = "unfinished".to_string();
                        if let Choice::Nobody(why) = self.choose(&orders[index], &state, &running.values().copied().collect()) {
                            report[index].final_message = self.explain(&orders[index], &error, &why, &state);
                        } else {
                            waiting.push(index);
                            waiting.sort_unstable();
                        }
                    }
                    Err(error) => report[index].final_message = error.to_string(),
                }
            }
        });
        let mut unexpected = Vec::new();
        if let (Some(workspace), Some(before)) = (&workspace, before) {
            if let Some(after) = Inventory::read(workspace) {
                unexpected = after.changed_since(&before.files).into_iter().filter(|path| !orders.iter().any(|order| owns(order.files.as_deref(), path))).take(LISTED).collect();
            }
        }
        let (git_changes, git_scan_incomplete) = match (&workspace, &git_before) {
            (Some(workspace), Some(before)) => {
                let after = confine::git_manifest(workspace);
                (confine::manifest_changes(before, &after), confine::manifest_incomplete(before, &after))
            }
            _ => (Vec::new(), false),
        };
        let open: Vec<String> = report.iter().filter(|part| !part.is_finished()).map(|part| format!("{} ({})", part.number, part.title)).collect();
        let mut next = "Inspect each finished part, check that the parts fit together, and call review for every jobId.".to_string();
        if !open.is_empty() {
            next = format!("Not finished: part {}. Delegate only those again, or tell the user what they are waiting for. {next}", open.join(", "));
        }
        if !unexpected.is_empty() {
            next += " Files outside every part changed too. Find out why before you accept the result.";
        }
        if !git_changes.is_empty() || git_scan_incomplete {
            next += " Something in .git changed or could not be checked. Inspect .git/config and .git/hooks yourself.";
        }
        let interface: Vec<String> = orders.iter().filter_map(|order| order.job.as_ref()).flat_map(|job| job.interface_files.clone()).collect();
        if let Some(advice) = design_review(&interface, &state, orders.iter().any(WorkOrder::is_design)) {
            next = format!("{next} {advice}");
        }
        Ok(BatchResult {
            batch_id: batch,
            status: if open.is_empty() { "complete" } else { "incomplete" },
            finished: report.len() - open.len(),
            parts: report,
            unexpected_changes: unexpected,
            git_changes,
            git_scan_incomplete,
            next_step: next,
            schema: "delegate-relay.batch.v1",
        })
    }

    // Shared parts

    fn designer_for(&self, order: &WorkOrder, state: &WorkshopState) -> Option<Agent> {
        state.team.as_ref().and_then(|team| team.designer).filter(|_| order.is_design())
    }

    /// Who does this task now.
    fn choose(&self, order: &WorkOrder, state: &WorkshopState, taken: &BTreeSet<Agent>) -> Choice {
        let designer = self.designer_for(order, state);
        if let Some(designer) = designer {
            // Nobody takes over from the design advisor.
            if !order.handovers.is_empty() {
                return Choice::Nobody(String::new());
            }
            if taken.contains(&designer) || self.engine.is_working(designer) {
                return Choice::Wait;
            }
        }
        let wanted = Selection { kind: order.kind.as_deref(), for_project: order.workspace.is_some(), tried: order.tried.clone(), taken: taken.clone(), ..Default::default() };
        match self.select(&wanted) {
            Ok(agent) => Choice::Worker(agent),
            Err(error) if error.is_busy() => Choice::Wait,
            Err(error) => {
                let workers = state.team.as_ref().map(|team| team.workers.as_slice()).unwrap_or_default();
                let back = workers
                    .iter()
                    .filter(|agent| !order.tried.contains(agent) && self.standing(**agent, state).is_ok_and(|standing| standing == Standing::Resting))
                    .filter_map(|agent| self.engine.cooldown(*agent))
                    .map(|rest| rest.until)
                    .min();
                if designer.is_none() && back.is_some_and(|back| (back - Utc::now()).num_seconds() <= SHORT_WAIT) {
                    Choice::Wait
                } else {
                    Choice::Nobody(error.to_string())
                }
            }
        }
    }

    /// The next worker for a task that was not finished, waiting for one that is busy or
    /// about to be back. Without one, why there is none.
    fn successor(&self, order: &WorkOrder, state: &WorkshopState, deadline: Instant, control: &Control) -> std::result::Result<Agent, String> {
        while deadline.saturating_duration_since(Instant::now()) > LAST_START {
            if control.is_cancelled() {
                return Err("The request was stopped.".to_string());
            }
            self.settle_rests();
            match self.choose(order, state, &BTreeSet::new()) {
                Choice::Worker(next) => return Ok(next),
                Choice::Nobody(why) => return Err(why),
                // Nothing was started, so the primary can plan around it.
                Choice::Wait if order.handovers.is_empty() => return Err(String::new()),
                Choice::Wait => std::thread::sleep(LOOK_AGAIN.max(Duration::from_millis(20))),
            }
        }
        Err("The hour for this request ran out.".to_string())
    }

    /// Why a task is not finished, once nobody is left for it.
    fn explain(&self, order: &WorkOrder, error: &Error, reason: &str, state: &WorkshopState) -> String {
        let said = error.to_string();
        if let Some(designer) = self.designer_for(order, state) {
            let rest = if self.engine.is_resting(designer) { format!(" Its sign-in is fine, and nothing extra was bought. {}", self.rest_notes(&[designer])) } else { String::new() };
            return format!("{said}{rest} This is the user's design advisor. Tell the user now that the design part is waiting for it. Do not design it yourself or give it to another worker unless the user agrees.");
        }
        if order.handovers.len() <= 1 {
            return if order.tried.is_empty() && !reason.is_empty() && reason != said { format!("{said} {reason}") } else { said };
        }
        let each: Vec<String> = order.handovers.iter().map(Handover::text).collect();
        format!("No worker could finish this task. {} {reason}", each.join(" "))
    }

    /// A fault in one worker's thread must not leave the others waiting for its answer.
    pub(crate) fn attempt_safely(&self, order: &mut WorkOrder, agent: Agent, control: &Control) -> Result<Outcome> {
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| self.attempt(order, agent, control))).unwrap_or_else(|_| Err(Error::invalid("The app could not run this task. Please retry.")))
    }

    /// Lets one worker try a task, and keeps the record of it.
    pub fn attempt(&self, order: &mut WorkOrder, agent: Agent, control: &Control) -> Result<Outcome> {
        let _access = self.engine.lock_worker_access()?;
        let state = self.state()?;
        let log = TeamJobLog::new(&self.engine.root);
        let workspace = order.workspace.clone();
        let by_designer = self.designer_for(order, &state) == Some(agent);
        let reviewed = workspace.is_some() && !order.by_user;
        let model = self.selected_model(&state, agent)?;
        let mut job = TeamJob::new(self.client, agent, order.title.clone());
        job.timeout = Some(order.timeout);
        job.kind = order.kind.clone();
        job.part = order.part;
        job.by_user = order.by_user;
        job.taken_from = order.job.as_ref().map(|previous| previous.worker);
        log.save(&job)?;
        if let Some(mut previous) = order.job.clone() {
            previous.status = "handed_over".to_string();
            previous.handed_to = Some(agent);
            previous.review_required = false;
            log.save(&previous)?;
        }
        control.started(job.id, &self.engine);
        let stop_file = self.engine.stop_file(job.id);
        let before = workspace.as_deref().and_then(Inventory::read);
        // Work goes on without it, such as on a full disk. The task then cannot be taken back.
        let point = workspace.as_deref().zip(before.as_ref()).and_then(|(workspace, before)| Checkpoints::new(&self.engine).begin(job.id, workspace, before, order.files.clone()).ok());
        let assignment = Assignment {
            prompt: order.prompt(by_designer),
            workspace: workspace.clone(),
            timeout: order.timeout,
            stop_file: Some(stop_file.clone()),
            model: model.clone(),
            project_held: order.project_held,
            retries: None,
        };
        let outcome = (self.worker)(agent, &assignment);
        let _ = std::fs::remove_file(&stop_file);
        control.ended(job.id);
        // Without a launch nothing can have changed, and there is nothing to review.
        let launched = outcome.is_ok();
        let answer = match outcome {
            Ok(outcome) => {
                job.confinement = Some(outcome.confinement.name().to_string());
                job.git_changes = outcome.git_changes;
                job.git_scan_incomplete = outcome.git_scan_incomplete;
                outcome.answer
            }
            Err(refusal) => Err(refusal),
        };
        self.engine.note_answer(agent, &answer);
        if let (true, Some(workspace), Some(before)) = (launched, &workspace, &before) {
            if let Some(after) = Inventory::read(workspace) {
                let all: Vec<String> = after.changed_since(&before.files).into_iter().filter(|path| owns(order.files.as_deref(), path)).collect();
                if let Some(point) = &point {
                    point.finish(&after, &all);
                }
                let changes = Changes::new(&all);
                order.touched.extend(changes.files.iter().cloned());
                order.touched.sort();
                order.touched.dedup();
                job.interface_files = design::interface_files(&changes.files, workspace);
                job.changed_files = Some(changes.files);
                job.changed_file_count = Some(changes.total);
            }
        }
        drop(point);
        job.finished = Some(Utc::now());
        job.review_required = reviewed && launched && !matches!(answer, Err(Error::Busy(_)));
        let (status, message) = match &answer {
            Ok(answer) => (if reviewed { "needs_handoff" } else { "completed" }, answer.clone()),
            Err(error) => (
                match error {
                    Error::Busy(_) => "cancelled",
                    _ if job.review_required => "needs_handoff",
                    Error::Stopped | Error::Cancelled => "cancelled",
                    _ => {
                        job.failed = Some(true);
                        "failed"
                    }
                },
                error.to_string(),
            ),
        };
        if matches!(&answer, Err(error) if !matches!(error, Error::Busy(_) | Error::Stopped | Error::Cancelled)) {
            job.failed = Some(true);
        }
        job.status = status.to_string();
        job.result = Some(message.clone());
        // The work is done and paid for. Without its record it is still handed over, never done again.
        if log.save(&job).is_err() {
            let _ = log.save(&job);
        }
        let mut result = DelegateResult {
            status: job.status.clone(),
            provider: agent.provider_id(),
            model: model.unwrap_or_else(|| "default".to_string()),
            final_message: message.clone(),
            review_required: job.review_required,
            changed_files: if workspace.is_none() { Some(Vec::new()) } else { job.changed_files.clone() },
            changed_file_count: job.changed_file_count,
            schema: "delegate-relay.result.v1",
            job_id: job.id,
            billing: self.engine.billing(agent),
            confinement: job.confinement.clone(),
            git_changes: job.git_changes.clone(),
            git_scan_incomplete: job.git_scan_incomplete,
            next_step: design_review(&job.interface_files, &state, by_designer),
            handed_over_by: order.handovers.clone(),
        };
        let error = match answer {
            Ok(_) => {
                order.job = Some(job);
                return Ok(Outcome::Done(result));
            }
            Err(error) => error,
        };
        if error.is_busy() {
            // It never started. Whoever holds the assistant will be done sooner or later.
            result.status = "failed".to_string();
            std::thread::sleep(LOOK_AGAIN / 2);
            return Ok(Outcome::Unfinished(result, error));
        }
        order.job = Some(job);
        if matches!(error, Error::Stopped | Error::Cancelled) {
            return Ok(Outcome::Stopped(result));
        }
        order.handovers.push(Handover { provider: agent.provider_id(), reason: message.clone() });
        // The refusal seldom says for how long, and the provider's numbers do.
        self.settle_rests();
        let attempts = order.attempts.entry(agent).or_default();
        *attempts += 1;
        // One that reached a limit may have this task again after its rest, once.
        if !self.engine.is_resting(agent) || *attempts > 1 {
            order.tried.insert(agent);
        }
        // Nobody else can work in a project that is taken.
        if message == crate::engine::PROJECT_IN_USE {
            order.tried.extend(Agent::ALL);
        }
        Ok(Outcome::Unfinished(result, error))
    }
}

/// Interface work done by someone else still goes past the design advisor.
fn design_review(files: &[String], state: &WorkshopState, asked: bool) -> Option<String> {
    let designer = state.team.as_ref().and_then(|team| team.designer).filter(|_| !asked && !files.is_empty())?;
    let some = files.iter().take(8).cloned().collect::<Vec<_>>().join(", ");
    Some(format!(
        "This task changed interface files ({some}). The user's design advisor, {}, is the reference for UI/UX: delegate a design review of them with kind design before you finish, and act on what it finds.",
        designer.label()
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cooldown::Reason;
    use crate::testing::{answered, Harness};
    use std::sync::atomic::AtomicUsize;
    use std::sync::Arc;

    const SPENT: &str = "The worker stopped: You've reached your 5-hour usage limit. Your quota will reset when the current 5-hour window ends.";

    fn crew(workers: &[Agent]) -> Harness {
        Harness::new(TeamSettings { primary: Agent::Claude, advisor: None, designer: None, workers: workers.to_vec() })
    }

    fn part(brief: &str, files: &[&str]) -> BatchPart {
        BatchPart { brief: brief.to_string(), files: Some(files.iter().map(ToString::to_string).collect()), ..Default::default() }
    }

    fn jobs(harness: &Harness) -> Vec<TeamJob> {
        TeamJobLog::new(&harness.engine.root).recent(50).unwrap()
    }

    #[test]
    fn a_spent_plan_hands_its_task_to_the_next_worker_with_the_half_done_files() {
        let harness = crew(&[Agent::Kimi, Agent::Codex]);
        let bridge = harness.with_worker(|agent, task| {
            let Some(project) = &task.workspace else { return answered(Ok("text")) };
            let file = project.join("page.txt");
            if agent == Agent::Kimi {
                std::fs::write(file, "half").unwrap();
                return answered(Err(Error::invalid(SPENT)));
            }
            assert!(task.prompt.contains("half done: page.txt"), "{}", task.prompt);
            std::fs::write(file, "whole page").unwrap();
            answered(Ok("finished"))
        });
        let result = bridge.delegate(harness.delegate("Write it")).unwrap();
        assert_eq!((result.status.as_str(), result.provider.as_str()), ("needs_handoff", "codex-official"));
        assert_eq!(result.handed_over_by.iter().map(|handover| handover.provider.as_str()).collect::<Vec<_>>(), ["kimi-official"]);
        let jobs = jobs(&harness);
        let first = jobs.iter().find(|job| job.worker == Agent::Kimi).unwrap();
        assert_eq!((first.status.as_str(), first.handed_to, first.review_required, first.failed), ("handed_over", Some(Agent::Codex), false, Some(true)));
        assert_eq!(jobs.iter().find(|job| job.worker == Agent::Codex).unwrap().taken_from, Some(Agent::Kimi));
        assert_eq!(harness.engine.cooldown(Agent::Kimi).unwrap().reason, Reason::Plan);
        assert_eq!(serde_json::to_value(bridge.status().unwrap()).unwrap()["providers"]["kimi-official"]["status"], "resting");
        // It is not asked again at once.
        assert_eq!(bridge.delegate(DelegateRequest { brief: "y", ..Default::default() }).unwrap().provider, "codex-official");
        assert_eq!(TeamJobLog::new(&harness.engine.root).recent(50).unwrap().iter().filter(|job| job.worker == Agent::Kimi).count(), 1);
    }

    #[test]
    fn a_team_with_no_plan_left_says_so_instead_of_blaming_the_sign_in() {
        let harness = crew(&[Agent::Kimi]);
        let bridge = harness.with_worker(|_, _| answered(Err(Error::invalid(SPENT))));
        for _ in 0..2 {
            let error = bridge.delegate(DelegateRequest { brief: "x", ..Default::default() }).unwrap_err().to_string();
            assert!(error.contains("sign-ins are fine") && error.contains("Kimi"), "{error}");
        }
    }

    #[test]
    fn everyone_gets_one_try_in_the_users_order() {
        let harness = crew(&[Agent::Kimi, Agent::Gemini, Agent::Codex]);
        harness.change(|state| {
            let orders = [("code".to_string(), vec![Agent::Gemini, Agent::Codex, Agent::Kimi])].into_iter().collect();
            state.delegation_policy = Some(DelegationPolicy { orders, ..Default::default() });
        });
        let seen = Arc::new(Mutex::new(Vec::new()));
        let asked = seen.clone();
        let bridge = harness.with_worker(move |agent, _| {
            asked.lock().unwrap().push(agent);
            answered(Err(Error::invalid(format!("{} broke", agent.raw()))))
        });
        let error = bridge.delegate(DelegateRequest { brief: "x", kind: Some("code"), ..Default::default() }).unwrap_err().to_string();
        assert!(error.starts_with("No worker could finish this task.") && error.contains("codex broke"), "{error}");
        assert_eq!(*seen.lock().unwrap(), [Agent::Gemini, Agent::Codex, Agent::Kimi]);
    }

    #[test]
    fn the_users_own_stop_is_not_handed_to_someone_else() {
        let harness = crew(&[Agent::Kimi, Agent::Codex]);
        let result = harness.with_worker(|_, _| answered(Err(Error::Stopped))).delegate(DelegateRequest { brief: "x", ..Default::default() }).unwrap();
        assert_eq!((result.status.as_str(), jobs(&harness).len()), ("cancelled", 1));
        assert!(harness.engine.last_cooldown(Agent::Kimi).is_none());
    }

    #[test]
    fn parts_run_at_the_same_time_and_come_back_in_their_order() {
        let harness = crew(&[Agent::Kimi, Agent::Codex]);
        let together = Arc::new(AtomicUsize::new(0));
        let bridge = harness.with_worker(move |agent, task| {
            together.fetch_add(1, Ordering::SeqCst);
            // Each waits for the other, which only works when both really run together.
            let deadline = Instant::now() + Duration::from_secs(10);
            while together.load(Ordering::SeqCst) < 2 && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(5));
            }
            assert_eq!(together.load(Ordering::SeqCst), 2);
            let name = &task.prompt[..2];
            std::fs::write(task.workspace.as_ref().unwrap().join(format!("{name}.txt")), agent.raw()).unwrap();
            answered(Ok(name))
        });
        let parts = [part("ar texts", &["ar.txt"]), part("tr texts", &["./tr.txt"])];
        let result = bridge.delegate_batch(&parts, harness.project.to_str(), Some(60), false, &Control::default()).unwrap();
        assert_eq!((result.status, result.finished), ("complete", 2), "{result:?}");
        assert!(result.unexpected_changes.is_empty());
        assert_eq!(result.parts.iter().map(|part| part.final_message.as_str()).collect::<Vec<_>>(), ["ar", "tr"]);
        assert_eq!(result.parts[1].changed_files, Some(vec!["tr.txt".to_string()]), "each part lists only its own files");
        assert!(jobs(&harness).iter().all(|job| job.part.is_some_and(|part| part.batch == result.batch_id && part.of == 2)));
    }

    #[test]
    fn the_parts_of_a_worker_that_hits_its_limit_go_to_the_others() {
        let harness = crew(&[Agent::Kimi, Agent::Codex, Agent::Gemini]);
        let bridge = harness.with_worker(|agent, task| {
            if agent == Agent::Kimi {
                return answered(Err(Error::invalid("Kimi returned HTTP 429. The account reached a limit at the service, or its balance ran out.")));
            }
            answered(Ok(&task.prompt[..1]))
        });
        let parts: Vec<BatchPart> = (1..=6).map(|number| BatchPart { brief: format!("{number} of the texts"), ..Default::default() }).collect();
        let result = bridge.delegate_batch(&parts, None, Some(60), false, &Control::default()).unwrap();
        assert_eq!(result.status, "complete", "{result:?}");
        assert!(result.parts.iter().all(|part| part.final_message == part.number.to_string() && part.provider.as_deref() != Some("kimi-official")));
        assert_eq!(result.parts.iter().filter(|part| !part.handed_over_by.is_empty()).count(), 1, "it gets no second part while it rests");
    }

    #[test]
    fn a_part_nobody_can_finish_is_named_and_the_rest_is_kept() {
        let harness = crew(&[Agent::Kimi, Agent::Codex]);
        let bridge = harness.with_worker(|_, task| if task.prompt.starts_with("bad") { answered(Err(Error::invalid("cannot"))) } else { answered(Ok("good")) });
        let parts = ["good one", "bad one", "good two"].map(|brief| BatchPart { brief: brief.to_string(), ..Default::default() });
        let result = bridge.delegate_batch(&parts, None, Some(60), false, &Control::default()).unwrap();
        assert_eq!((result.status, result.finished), ("incomplete", 2));
        assert_eq!(result.parts[1].status, "unfinished");
        assert!(result.next_step.starts_with("Not finished: part 2 (bad one)."), "{}", result.next_step);
        // In order, nothing follows a part that is not finished.
        let result = harness.with_worker(|_, task| if task.prompt.starts_with("bad") { answered(Err(Error::invalid("cannot"))) } else { answered(Ok("good")) }).delegate_batch(&parts, None, Some(60), true, &Control::default()).unwrap();
        assert_eq!(result.parts[2].final_message, "Not started.");
    }

    #[test]
    fn a_change_outside_every_part_is_reported() {
        let harness = crew(&[Agent::Kimi, Agent::Codex]);
        let bridge = harness.with_worker(|_, task| {
            std::fs::write(task.workspace.as_ref().unwrap().join("stray.txt"), "x").unwrap();
            answered(Ok("done"))
        });
        let parts = [part("a", &["a"]), part("b", &["b"])];
        let result = bridge.delegate_batch(&parts, harness.project.to_str(), Some(60), false, &Control::default()).unwrap();
        assert_eq!(result.unexpected_changes, ["stray.txt"]);
    }

    #[test]
    fn a_cancelled_batch_hands_out_nothing_more() {
        let harness = crew(&[Agent::Kimi]);
        let control = Arc::new(Control::default());
        let (engine, mine) = (harness.engine.clone(), control.clone());
        let bridge = harness.with_worker(move |_, task| {
            mine.cancel(&engine);
            assert!(task.stop_file.as_ref().unwrap().exists(), "the worker is told to stop");
            answered(Err(Error::Stopped))
        });
        let parts = ["one", "two"].map(|brief| BatchPart { brief: brief.to_string(), ..Default::default() });
        let result = bridge.delegate_batch(&parts, None, Some(60), false, &control).unwrap();
        assert_eq!(result.parts.iter().map(|part| part.status.as_str()).collect::<Vec<_>>(), ["cancelled", "unfinished"]);
        assert_eq!(jobs(&harness).len(), 1);
    }

    #[test]
    fn no_file_belongs_to_two_parts() {
        let project = Path::new("/home/me/project");
        let read = |parts: &[BatchPart], shared| scopes(parts, Some(project), shared).map_err(|error| error.to_string());
        assert_eq!(read(&[part("a", &["src/", "./b.txt"]), part("b", &[])], false).unwrap(), [vec!["src", "b.txt"], vec![]]);
        for (one, other) in [("src", "src/a.rs"), ("A.txt", "a.txt")] {
            let parts = [part("a", &[one]), part("b", &[other])];
            assert!(read(&parts, false).unwrap_err().contains("Give each file to one part"), "{one} {other}");
            assert!(read(&parts, true).is_ok(), "one after the other they may share it");
        }
        for odd in ["../x", "a/../b", "*.rs", "", ".git/config", "/etc/passwd"] {
            assert!(read(&[part("a", &[odd])], false).is_err(), "{odd}");
        }
        assert!(scopes(&[part("a", &["x"])], None, false).is_err());
    }

    #[test]
    fn interface_work_by_someone_else_goes_past_the_design_advisor() {
        let harness = Harness::new(TeamSettings { primary: Agent::Claude, advisor: None, designer: Some(Agent::Gemini), workers: vec![Agent::Kimi] });
        let bridge = harness.with_worker(|_, task| {
            std::fs::write(task.workspace.as_ref().unwrap().join("page.css"), "a{}").unwrap();
            answered(Ok("done"))
        });
        let result = bridge.delegate(harness.delegate("x")).unwrap();
        assert!(result.next_step.unwrap().contains("Gemini"));
        assert_eq!(harness.last_job().interface_files, ["page.css"]);
    }

    #[test]
    fn an_answer_is_handed_over_even_when_its_record_cannot_be_saved() {
        let harness = crew(&[Agent::Kimi, Agent::Codex]);
        let root = harness.engine.root.clone();
        let bridge = harness.with_worker(move |_, _| {
            crate::log::open(&root).unwrap().execute_batch("CREATE TRIGGER IF NOT EXISTS full BEFORE UPDATE ON team_jobs BEGIN SELECT RAISE(ABORT, 'full'); END").unwrap();
            answered(Ok("the answer"))
        });
        let result = bridge.delegate(DelegateRequest { brief: "x", ..Default::default() }).unwrap();
        assert_eq!((result.final_message.as_str(), result.provider.as_str()), ("the answer", "kimi-official"));
    }
}
