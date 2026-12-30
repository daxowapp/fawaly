use crate::confine;
use crate::engine::Engine;
use crate::health::{assistant_problem, Problem};
use crate::log::{ApiUsage, ConsultLog, TeamJobLog};
use crate::long_work::LongWorkReport;
use crate::model::*;
use crate::native::{self, Assignment, WorkerOutcome};
use crate::plan_limits::PlanLimits;
use crate::store::{ApiAssistantStore, WorkshopStore};
use crate::{Error, Result};
use chrono::{DateTime, Local, Utc};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use uuid::Uuid;

/// `Err` means nothing was launched; a launched worker's failure is in the outcome.
pub type WorkerFn = Arc<dyn Fn(Agent, &Assignment) -> Result<WorkerOutcome> + Send + Sync>;
pub type ReadyFn = Arc<dyn Fn(Agent) -> bool + Send + Sync>;
pub type LimitsFn = Arc<dyn Fn(Agent) -> Option<PlanLimits> + Send + Sync>;

/// Longer than a live engine needs between saving a job and locking its worker.
const STARTING_JOB_SECONDS: i64 = 60;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Availability {
    pub provider: String,
    pub status: String,
    pub worker_model: Option<String>,
    pub billing: &'static str,
    /// Until when it gets no new work, because it reached a limit or just failed.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resting_until: Option<DateTime<Utc>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub providers: BTreeMap<String, Availability>,
    pub advisor: AdvisorSettings,
    pub team: Option<TeamSettings>,
    pub delegation: DelegationPolicy,
    pub project_directory: Option<PathBuf>,
    /// Every folder the user lets workers change.
    pub approved_projects: Vec<PathBuf>,
    pub active: Vec<String>,
    /// Work that goes on without a conversation, open or ended in the last days.
    pub long_work: Vec<LongWorkReport>,
    pub language: &'static str,
    pub platform: &'static str,
    pub schema: &'static str,
    pub version: &'static str,
}

/// Whether an assigned worker may take a task, busy or not, and what stops it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Standing {
    Ready,
    NotConnected,
    LimitReached,
    Resting,
    PayPerUse,
}

#[derive(Clone)]
pub struct Bridge {
    pub engine: Engine,
    pub client: Option<Agent>,
    pub(crate) worker: WorkerFn,
    pub(crate) ready: ReadyFn,
    /// Whether this OS and the user's settings let a worker edit a project.
    pub(crate) takes_project: ReadyFn,
    pub(crate) limits: LimitsFn,
    /// Whether this session has tried to consult the advisor. Shared by every clone,
    /// because each tool call runs on its own thread.
    consulted: Arc<AtomicBool>,
}

/// Who a task needs.
#[derive(Default)]
pub struct Selection<'a> {
    pub pinned: Option<&'a str>,
    pub consultation: bool,
    pub kind: Option<&'a str>,
    /// The task edits a project.
    pub for_project: bool,
    /// Could not finish this task.
    pub tried: BTreeSet<Agent>,
    /// Already have a part of the same request.
    pub taken: BTreeSet<Agent>,
}

const DESIGN_WAITS: &str = " This is the user's design advisor. Tell the user now that the design part is waiting for it. Do not design it yourself or give it to another worker unless the user agrees.";

impl Bridge {
    pub fn new(engine: Engine, client: Option<Agent>) -> Self {
        let for_worker = engine.clone();
        let for_ready = engine.clone();
        let for_projects = engine.clone();
        let for_limits = engine.clone();
        Self {
            engine,
            client,
            worker: Arc::new(move |agent, task| native::run(&for_worker, agent, task)),
            ready: Arc::new(move |agent| for_ready.is_ready(agent)),
            takes_project: Arc::new(move |agent| {
                let landlock = for_projects.runner(agent).is_some() && confine::landlock_available(for_projects.helper.as_deref());
                native::choose_confinement(&for_projects, agent, true, landlock).is_ok()
            }),
            limits: Arc::new(move |agent| PlanLimits::read(&for_limits, agent)),
            consulted: Arc::new(AtomicBool::new(false)),
        }
    }

    pub fn with_doubles(engine: Engine, client: Option<Agent>, worker: WorkerFn, ready: ReadyFn) -> Self {
        Self { engine, client, worker, ready, takes_project: Arc::new(|_| true), limits: Arc::new(|_| None), consulted: Arc::new(AtomicBool::new(true)) }
    }

    #[cfg(test)]
    pub(crate) fn limited_to(mut self, takes_project: ReadyFn) -> Self {
        self.takes_project = takes_project;
        self
    }

    #[cfg(test)]
    fn not_yet_consulted(self) -> Self {
        self.consulted.store(false, Ordering::Relaxed);
        self
    }

    /// A model can skip a step of its instructions, so the user's advisor policy is
    /// enforced here. One attempt per session is enough, because an advisor that is
    /// busy or failing must not block the work.
    pub(crate) fn require_consultation(&self, state: &WorkshopState, edits_project: bool) -> Result<()> {
        let required = edits_project && state.advisors.mode == AdvisorMode::Important && state.team.as_ref().is_some_and(|team| team.advisor.is_some());
        if required && !self.consulted.load(Ordering::Relaxed) {
            return Err(Error::invalid("The user's advisor policy requires a consultation before project work. Call consult with your proposed plan, record your decision with consult_decide, then delegate again."));
        }
        Ok(())
    }

    pub(crate) fn state(&self) -> Result<WorkshopState> {
        WorkshopStore::new(&self.engine.root).load()
    }

    pub(crate) fn settle_rests(&self) {
        self.engine.settle_rests(self.limits.as_ref());
    }

    fn has_capacity(&self, agent: Agent) -> Result<bool> {
        // The local cap counts requests the app sends itself.
        if self.engine.runner(agent).is_some() {
            return Ok(true);
        }
        match ApiAssistantStore::new(&self.engine.root).load(agent)? {
            Some(profile) => Ok(ApiUsage::new(&self.engine.root).totals(agent)?.requests < i64::from(profile.daily_request_limit)),
            None => Ok(true),
        }
    }

    pub(crate) fn selected_model(&self, state: &WorkshopState, agent: Agent) -> Result<Option<String>> {
        if let Some(model) = state.worker_models.get(agent.raw()) {
            return Ok(Some(model.clone()));
        }
        if agent.is_native() {
            return Ok(None);
        }
        Ok(ApiAssistantStore::new(&self.engine.root).load(agent)?.map(|profile| profile.model))
    }

    pub fn standing(&self, agent: Agent, state: &WorkshopState) -> Result<Standing> {
        Ok(if !(self.ready)(agent) {
            Standing::NotConnected
        } else if self.engine.waits_for_paid_approval(agent, state) {
            Standing::PayPerUse
        } else if !self.has_capacity(agent)? {
            Standing::LimitReached
        } else if self.engine.is_resting(agent) {
            Standing::Resting
        } else {
            Standing::Ready
        })
    }

    pub fn status(&self) -> Result<Status> {
        let state = self.state()?;
        let mut providers = BTreeMap::new();
        for agent in Agent::ALL {
            let configured = if agent.is_native() { None } else { ApiAssistantStore::new(&self.engine.root).load(agent)? };
            let status = match self.standing(agent, &state)? {
                Standing::PayPerUse => "paid_use_not_allowed",
                Standing::LimitReached => "local_limit_reached",
                Standing::NotConnected if configured.as_ref().is_some_and(|profile| !profile.enabled) => "paused",
                Standing::NotConnected => "authentication_required",
                _ if self.engine.is_working(agent) => "busy",
                Standing::Resting => "resting",
                Standing::Ready => "available",
            };
            let worker_model = state.worker_models.get(agent.raw()).cloned().or(configured.map(|profile| profile.model));
            let resting_until = self.engine.cooldown(agent).map(|rest| rest.until);
            providers.insert(agent.provider_id(), Availability { provider: agent.provider_id(), status: status.to_string(), worker_model, billing: self.engine.billing(agent), resting_until });
        }
        let mut advisor = state.advisors.clone();
        if let Some(team) = &state.team {
            advisor.seats = team
                .advisor
                .map(|agent| {
                    vec![AdvisorSeat {
                        provider: agent.provider_id(),
                        model: providers.get(&agent.provider_id()).and_then(|entry| entry.worker_model.clone()).unwrap_or_else(|| "default".to_string()),
                        enabled: (self.ready)(agent),
                    }]
                })
                .unwrap_or_default();
        }
        Ok(Status {
            providers,
            advisor,
            team: state.team.clone(),
            delegation: state.delegation_policy.clone().unwrap_or_default(),
            project_directory: state.project_directory.clone(),
            approved_projects: self.engine.workspaces()?.into_iter().map(PathBuf::from).collect(),
            active: TeamJobLog::new(&self.engine.root).running()?.iter().map(|job| job.id.to_string()).collect(),
            long_work: self.current_long_work()?,
            language: if state.arabic { "ar" } else { "en" },
            platform: std::env::consts::OS,
            schema: "delegate-relay.availability.v1",
            version: concat!("desktop-", env!("CARGO_PKG_VERSION")),
        })
    }

    pub fn is_ready(&self, agent: Agent) -> bool {
        (self.ready)(agent)
    }

    /// Assigned workers that may edit a project now, busy or not.
    pub fn project_workers(&self) -> Result<Vec<Agent>> {
        let state = self.state()?;
        let workers = state.team.as_ref().map(|team| team.workers.clone()).unwrap_or_default();
        let mut fit = Vec::new();
        for agent in workers {
            if self.standing(agent, &state)? == Standing::Ready && (self.takes_project)(agent) {
                fit.push(agent);
            }
        }
        Ok(fit)
    }

    /// None when the team has no design advisor.
    pub fn designer_standing(&self) -> Result<Option<(Agent, Standing)>> {
        let state = self.state()?;
        state.team.as_ref().and_then(|team| team.designer).map(|designer| Ok((designer, self.standing(designer, &state)?))).transpose()
    }

    /// Why the design advisor cannot take work, for the user and the primary to read.
    pub fn designer_problem(&self, arabic: bool) -> Option<String> {
        let (agent, standing) = self.designer_standing().ok()??;
        let name = agent.label();
        let (ar, en) = match standing {
            Standing::Ready => return None,
            Standing::LimitReached => (format!("{name} وصل حد الطلبات اليومي"), format!("{name} reached its daily request limit")),
            Standing::Resting if self.engine.cooldown(agent).is_some_and(|rest| rest.reason == crate::cooldown::Reason::Rate) => {
                (format!("{name} وصل حد الطلبات مؤقتًا"), format!("{name} has had too many requests for now"))
            }
            Standing::Resting => (format!("حد اشتراك {name} خلص دلوقتي"), format!("{name}'s plan has no use left for now")),
            Standing::PayPerUse => (format!("{name} بيتحاسب بالاستخدام وإنت مش سامح بالدفع"), format!("{name} bills per use, and you have not allowed that")),
            Standing::NotConnected => match assistant_problem(&self.engine, agent) {
                Some(Problem::KeyNeeded | Problem::KeyUnreadable) => (format!("مفتاح {name} ناقص أو مش مقروء"), format!("{name}'s key is missing or cannot be read")),
                Some(Problem::AssistantPaused) => (format!("{name} متوقف"), format!("{name} is paused")),
                _ => (format!("{name} مش متوصل أو دخوله انتهى"), format!("{name} is not connected, or its sign-in ended")),
            },
        };
        Some(if arabic { ar } else { en })
    }

    /// What the user can do about it. A rest ends by itself.
    pub fn designer_advice(&self, arabic: bool) -> &'static str {
        match (self.designer_standing(), arabic) {
            (Ok(Some((_, Standing::Resting))), true) => "هيرجع لوحده، ومفيش حاجة محتاجة تتصلّح.",
            (Ok(Some((_, Standing::Resting))), false) => "It comes back by itself, and there is nothing to fix.",
            (_, true) => "افتح الفواعلي وهتلاقي الحل في الرئيسية.",
            (_, false) => "Open Sudo Interns. Home shows how to fix it.",
        }
    }

    /// A worker this OS or the user's settings keep out of project work is passed over. If
    /// it is all that remains, it is still chosen, so the launch records its refusal and
    /// the reason.
    pub fn select(&self, wanted: &Selection<'_>) -> Result<Agent> {
        let state = self.state()?;
        let Some(team) = &state.team else {
            return Err(Error::invalid("Set up your team in Sudo Interns before delegating."));
        };
        team.validate()?;
        if self.client != Some(team.primary) {
            return Err(Error::invalid("Open this team from its configured primary agent."));
        }
        let consultation = wanted.consultation;
        // The user picked their one advisor by name, so its billing needs no second yes.
        let unpaid = |agent: Agent| !consultation && self.engine.waits_for_paid_approval(agent, &state);
        let pinned = wanted.pinned.map(|value| Agent::from_provider(value).ok_or_else(|| Error::invalid("Choose a connected provider from the Fawaly team roster."))).transpose()?;
        let available = |agent: Agent| -> Result<Agent> {
            if !(self.ready)(agent) {
                return Err(self.unavailable(&[agent]));
            }
            if unpaid(agent) {
                return Err(paid_use(agent));
            }
            if !self.has_capacity(agent)? {
                return Err(Error::invalid("This assistant reached its local daily request cap. No provider request was sent."));
            }
            Ok(agent)
        };
        if let (false, Some("design"), Some(designer)) = (consultation, wanted.kind, team.designer) {
            if pinned.is_some_and(|pinned| pinned != designer) {
                return Err(Error::invalid(format!("Design work goes to the user's design advisor, {}. Delegate it again without a provider.", designer.label())));
            }
            return available(designer).map_err(|error| Error::invalid(format!("{error}{DESIGN_WAITS}")));
        }
        let policy = state.delegation_policy.clone().unwrap_or_default();
        let mut allowed: Vec<Agent> = if consultation { team.advisor.into_iter().collect() } else { policy.workers(wanted.kind, team) };
        // Asked for by name, the design advisor may take other work too.
        if !consultation && pinned.is_some() && pinned == team.designer && !allowed.contains(&pinned.unwrap()) {
            allowed.extend(pinned);
        }
        allowed.retain(|agent| !wanted.tried.contains(agent));
        if let Some(pinned) = pinned {
            if !allowed.contains(&pinned) {
                return Err(Error::invalid(if consultation { "Choose a connected advisor in team setup." } else { "Choose a worker in team setup before delegating." }));
            }
            return available(pinned);
        }
        if wanted.for_project {
            let fit: Vec<Agent> = allowed.iter().copied().filter(|agent| (self.takes_project)(*agent)).collect();
            if !fit.is_empty() || !wanted.tried.is_empty() {
                allowed = fit;
            }
        }
        if allowed.is_empty() {
            return Err(Error::invalid(if !wanted.tried.is_empty() {
                "No other worker is left for this task."
            } else if consultation {
                "Choose a connected advisor in team setup."
            } else {
                "Choose a worker in team setup before delegating."
            }));
        }
        let ready: Vec<Agent> = allowed.iter().copied().filter(|agent| (self.ready)(*agent)).collect();
        let Some(first) = ready.first() else { return Err(self.unavailable(&allowed)) };
        let payable: Vec<Agent> = ready.iter().copied().filter(|agent| !unpaid(*agent)).collect();
        if payable.is_empty() {
            return Err(paid_use(*first));
        }
        let working = |agent: Agent| wanted.taken.contains(&agent) || self.engine.is_working(agent);
        let mut free = Vec::new();
        let mut full = false;
        for agent in &payable {
            if !self.has_capacity(*agent)? {
                full = true;
            } else if !working(*agent) && (consultation || !self.engine.is_resting(*agent)) {
                free.push(*agent);
            }
        }
        // The user's order, except that one that just failed goes after the others.
        if let Some(chosen) = free.iter().find(|agent| consultation || self.engine.cooldown(**agent).is_none()).or(free.first()) {
            return Ok(*chosen);
        }
        if full {
            return Err(Error::invalid("Assigned workers reached their local daily request cap. Adjust it in Sudo Interns or wait for the next UTC day."));
        }
        let resting: Vec<Agent> = payable.iter().copied().filter(|agent| self.engine.is_resting(*agent)).collect();
        if !resting.is_empty() && !ready.iter().any(|agent| working(*agent)) {
            return Err(Error::invalid(format!(
                "Every worker that could take this has reached its limit for now. {} Their sign-ins are fine, and nothing extra was bought. Tell the user when work can go on.",
                self.rest_notes(&resting)
            )));
        }
        Err(Error::busy(if consultation { "Your advisor is busy. Retry when its current task finishes." } else { "Your assigned workers are busy. Retry after a current task finishes." }))
    }

    /// Who would get a task of this kind now, then who takes over from each of them, and why
    /// it goes no further. It asks nobody anything.
    pub fn relay(&self, kind: &str) -> (Vec<Agent>, String) {
        let mut workers: Vec<Agent> = Vec::new();
        while workers.len() < Agent::ALL.len() {
            match self.select(&Selection { kind: Some(kind), tried: workers.iter().copied().collect(), ..Default::default() }) {
                // Nobody takes over from the design advisor.
                Ok(next) if workers.contains(&next) => break,
                Ok(next) => workers.push(next),
                Err(error) => {
                    let end = if workers.is_empty() { error.to_string() } else { String::new() };
                    return (workers, end);
                }
            }
        }
        (workers, String::new())
    }

    /// Tells the primary what is wrong, so that it can tell the user instead of giving up.
    fn unavailable(&self, agents: &[Agent]) -> Error {
        let reasons: Vec<String> = agents
            .iter()
            .map(|agent| {
                let reason = match assistant_problem(&self.engine, *agent) {
                    Some(Problem::SignInNeeded) if self.engine.executable(*agent).is_some() => "needs the user to sign in again.",
                    Some(Problem::KeyNeeded) => "has no saved key.",
                    Some(Problem::KeyUnreadable) => "has a saved key, but this computer does not let the app read it.",
                    Some(Problem::AssistantPaused) => "is paused by the user.",
                    _ => "is not ready, or its tool is not installed.",
                };
                format!("{} {reason}", agent.label())
            })
            .collect();
        Error::invalid(format!("{} No request was sent. Tell the user to open Sudo Interns. Home shows what to fix, with a button for it.", reasons.join(" ")))
    }

    /// When each of them is tried again, for the primary to pass on.
    pub(crate) fn rest_notes(&self, agents: &[Agent]) -> String {
        let notes = agents.iter().filter_map(|agent| {
            let rest = self.engine.cooldown(*agent)?;
            let until = rest.until.with_timezone(&Local);
            let time = until.format(if until.date_naive() == Local::now().date_naive() { "%H:%M" } else { "%b %-d, %H:%M" });
            Some(if rest.stated { format!("{}'s plan starts over at {time}.", agent.label()) } else { format!("{} is tried again at {time}.", agent.label()) })
        });
        notes.collect::<Vec<_>>().join(" ")
    }

    /// Closes jobs left running by an engine that died. A job whose worker lock
    /// is held, or that only just started, may belong to a live engine and stays.
    pub fn mark_interrupted_jobs(&self) -> Result<usize> {
        let log = TeamJobLog::new(&self.engine.root);
        let settled = Utc::now() - chrono::Duration::seconds(STARTING_JOB_SECONDS);
        let mut marked = 0;
        for job in log.running()?.into_iter().filter(|job| job.started < settled) {
            let Ok(_held) = self.engine.lock_worker(job.worker, None) else { continue };
            if log.mark_interrupted(job.id)? {
                marked += 1;
                self.note_what_it_left(job.id)?;
            }
        }
        Ok(marked)
    }

    /// What a task that never came back had changed until now.
    pub(crate) fn note_what_it_left(&self, job: Uuid) -> Result<()> {
        let Some(changes) = crate::checkpoints::Checkpoints::new(&self.engine).recover(job) else { return Ok(()) };
        let log = TeamJobLog::new(&self.engine.root);
        if let Some(mut job) = log.get(job)? {
            job.changed_files = Some(changes.files);
            job.changed_file_count = Some(changes.total);
            log.save(&job)?;
        }
        Ok(())
    }

    pub fn consult(&self, question: &str, context: &str, reason: ConsultReason, provider: Option<&str>, continuing: Option<Uuid>) -> Result<ConsultRecord> {
        if question.trim().is_empty() || question.len() > 16 * 1024 {
            return Err(Error::invalid("Enter a question or task of up to 16 KB."));
        }
        if context.len() > 64 * 1024 {
            return Err(Error::invalid("Context can contain up to 64 KB."));
        }
        let client = self.client.ok_or_else(|| Error::invalid("Set the MCP client with --client codex or --client claude."))?;
        let state = self.state()?;
        let settings = state.advisors.clone();
        let log = ConsultLog::new(&self.engine.root);
        log.expire_open()?;
        let started = Utc::now();
        let previous = match continuing {
            Some(id) => {
                let record = log.get(id)?.filter(|record| {
                    record.caller == client
                        && record.status == ConsultStatus::Open
                        && (record.rounds.len() as u32) < settings.max_rounds
                        && provider.is_none_or(|value| Agent::from_provider(value).map(Agent::provider_id).as_deref() == Some(record.provider.as_str()))
                });
                Some(record.ok_or_else(|| Error::invalid("This consultation is unavailable for another round."))?)
            }
            None => None,
        };
        let effective = previous.as_ref().map_or(reason, |record| record.reason);
        if settings.mode == AdvisorMode::Off || (settings.mode != AdvisorMode::Important && effective != ConsultReason::UserRequest) {
            return Err(Error::invalid("The current advisor mode does not allow this request."));
        }
        self.consulted.store(true, Ordering::Relaxed);
        let request = Selection { pinned: previous.as_ref().map(|record| record.provider.as_str()).or(provider), consultation: true, ..Default::default() };
        let agent = self.select(&request)?;
        let prompt = consultation_prompt(question, context, previous.as_ref().map_or(&[], |record| record.rounds.as_slice()));
        let configured = self.selected_model(&state, agent)?;
        let model = match &previous {
            Some(record) if record.model_pinned => record.requested_model.clone(),
            _ => configured,
        };
        let assignment = Assignment { prompt, timeout: settings.timeout_minutes * 60, model: model.clone(), ..Default::default() };
        let outcome = (self.worker)(agent, &assignment);
        let outcome = match outcome {
            Ok(outcome) => outcome,
            Err(refusal) => {
                let refusal = Err(refusal);
                self.engine.note_answer::<()>(agent, &refusal);
                return Err(refusal.unwrap_err());
            }
        };
        self.engine.note_answer(agent, &outcome.answer);
        let confinement = outcome.confinement;
        let answer = outcome.answer?;
        let finished = Utc::now();
        let label = model.clone().unwrap_or_else(|| "default".to_string());
        let mut record = previous.clone().unwrap_or_else(|| ConsultRecord {
            id: Uuid::new_v4(),
            caller: client,
            reason,
            provider: agent.provider_id(),
            model: label.clone(),
            requested_model: None,
            model_pinned: false,
            mode_at_start: settings.mode,
            question: question.to_string(),
            context_sha256: Some(hex::encode(Sha256::digest(context.as_bytes()))),
            context_bytes: context.len(),
            rounds: Vec::new(),
            status: ConsultStatus::Open,
            decision: None,
            summary: None,
            created: started,
            updated: started,
            confinement: None,
        });
        record.confinement = Some(confinement.name().to_string());
        record.model = label;
        record.requested_model = model;
        record.model_pinned = true;
        let (advice, truncated) = cap_text(&answer, ADVICE_LIMIT);
        record.rounds.push(ConsultRound { index: record.rounds.len() + 1, prompt: question.to_string(), advice, truncated, status: "completed".to_string(), started_at: started, finished_at: finished });
        record.updated = finished;
        match &previous {
            Some(previous) => log.update(&record, previous)?,
            None => log.insert(&record)?,
        }
        Ok(record)
    }

    pub fn decide(&self, id: Uuid, decision: ConsultDecision, summary: &str) -> Result<ConsultRecord> {
        let log = ConsultLog::new(&self.engine.root);
        log.expire_open()?;
        let client = self.client;
        let previous = log
            .get(id)?
            .filter(|record| Some(record.caller) == client && record.status == ConsultStatus::Open && summary.len() <= 2048)
            .ok_or_else(|| Error::invalid("Choose an open consultation and a summary of at most 2 KB."))?;
        let mut record = previous.clone();
        record.status = ConsultStatus::Closed;
        record.decision = Some(decision);
        record.summary = Some(summary.to_string());
        record.updated = Utc::now();
        log.update(&record, &previous)?;
        Ok(record)
    }

    pub fn review(&self, id: Uuid, decision: ReviewDecision, summary: &str, verification: &str, score: Option<u8>) -> Result<TeamJob> {
        let primary = self.client.filter(|client| self.state().ok().and_then(|state| state.team).is_some_and(|team| team.primary == *client));
        let Some(primary) = primary else {
            return Err(Error::invalid("Only the configured primary can record a worker review."));
        };
        TeamJobLog::new(&self.engine.root).record_review(id, TeamReview { decision, primary, summary: summary.to_string(), verification: verification.to_string(), score, created: Utc::now() })
    }
}

fn paid_use(agent: Agent) -> Error {
    let name = agent.label();
    Error::invalid(format!("{name} bills per use, and the user has not allowed that. No request was sent. Use another worker. Only the user can change this: in Sudo Interns, switch {name} to a subscription on the Accounts page, or allow paid workers on the Rules page."))
}

pub fn consultation_prompt(question: &str, context: &str, previous: &[ConsultRound]) -> String {
    let header = "Give an independent, text-only second opinion. Identify risks and a concrete verification step. Use only the supplied text.".to_string();
    let current = format!("Question:\n{question}");
    let supplied = (!context.is_empty()).then(|| format!("Context supplied by the caller:\n{context}"));
    let mut parts = vec![header.clone()];
    parts.extend(previous.iter().map(|round| format!("Prior question:\n{}\nPrior advice:\n{}", round.prompt, round.advice)));
    parts.push(current.clone());
    parts.extend(supplied.clone());
    let text = parts.join("\n\n");
    if text.len() <= 120 * 1024 {
        return text;
    }
    // Keep the current question and context. Earlier rounds remain in the log.
    let mut short = vec![header, current];
    short.extend(supplied);
    short.join("\n\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::confine::Confinement;
    use crate::team_work::DelegateRequest;
    use crate::testing::{team, Harness};

    #[test]
    fn full_primary_consults_delegates_and_reviews() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]);
        let consult = bridge.consult("Is the plan sound?", "ctx", ConsultReason::Plan, None, None).unwrap();
        assert_eq!(consult.provider, "codex-official");
        assert_eq!(consult.context_bytes, 3);
        bridge.decide(consult.id, ConsultDecision::Adopted, "ok").unwrap();
        let result = bridge.delegate(harness.delegate("Do it")).unwrap();
        assert_eq!(result.status, "needs_handoff");
        assert!(result.review_required);
        assert_eq!(result.provider, "kimi-official");
        let job = bridge.review(result.job_id, ReviewDecision::Accepted, "looks right", "ran tests myself", Some(5)).unwrap();
        assert_eq!(job.status, "reviewed");
    }

    #[test]
    fn a_result_shows_what_the_worker_really_changed() {
        let harness = Harness::new(team());
        let idle = harness.bridge(Agent::Claude, &[]);
        idle.consult("Is the plan sound?", "", ConsultReason::Plan, None, None).unwrap();
        let result = idle.delegate(harness.delegate("x")).unwrap();
        assert_eq!(result.changed_files, Some(vec![]), "it says finished but changed nothing");
        let worker: WorkerFn = Arc::new(|_, task| {
            if let Some(project) = &task.workspace {
                std::fs::write(project.join("made.txt"), "x").unwrap();
            }
            Ok(WorkerOutcome { answer: Err(Error::invalid("cut off")), confinement: Confinement::AppEnforced, git_changes: vec![], git_scan_incomplete: false })
        });
        let busy = Bridge::with_doubles(harness.engine.clone(), Some(Agent::Claude), worker, Arc::new(|_| true));
        busy.consult("Is the plan sound?", "", ConsultReason::Plan, None, None).unwrap_err();
        let result = busy.delegate(harness.delegate("x")).unwrap();
        assert_eq!(result.changed_files, Some(vec!["made.txt".to_string()]), "a failed worker's edits are listed too");
        assert_eq!(harness.last_job().changed_file_count, Some(1));
    }

    #[test]
    fn every_failed_ending_keeps_the_git_report_and_the_limit() {
        let harness = Harness::new(team());
        let endings: [fn() -> Error; 3] = [|| Error::invalid("The worker exceeded its time limit."), || Error::Stopped, || Error::Cancelled];
        for ending in endings {
            let result = harness.failing_bridge(ending).delegate(harness.delegate("x")).unwrap();
            assert_eq!(result.status, "needs_handoff");
            assert!(result.review_required);
            assert_eq!(result.git_changes, vec!["added .git/hooks/pre-commit".to_string()]);
            assert_eq!(result.confinement.as_deref(), Some("landlock_git_monitored"));
            let job = harness.last_job();
            assert_eq!(job.git_changes, result.git_changes, "saved on the job as well");
            assert_eq!(job.confinement.as_deref(), Some("landlock_git_monitored"));
        }
    }

    #[test]
    fn an_incomplete_git_scan_is_reported_apart_from_changes() {
        let harness = Harness::new(team());
        let worker: WorkerFn = Arc::new(|_, _| Ok(WorkerOutcome { answer: Ok("done".to_string()), confinement: Confinement::LandlockGitMonitored, git_changes: vec![], git_scan_incomplete: true }));
        let bridge = Bridge::with_doubles(harness.engine.clone(), Some(Agent::Claude), worker, Arc::new(|_| true));
        let result = bridge.delegate(harness.delegate("x")).unwrap();
        assert!(result.git_scan_incomplete);
        assert!(result.git_changes.is_empty());
        assert!(harness.last_job().git_scan_incomplete);
    }

    #[test]
    fn a_consult_reports_its_limit_and_an_older_record_can_continue() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]);
        let first = bridge.consult("q", "", ConsultReason::Plan, None, None).unwrap();
        assert_eq!(first.confinement.as_deref(), Some("app_enforced"));
        let mut older = first.clone();
        older.confinement = None;
        ConsultLog::new(&harness.engine.root).update(&older, &first).unwrap();
        assert!(!serde_json::to_string(&older).unwrap().contains("confinement"), "stored as it was before the field existed");
        let next = bridge.consult("q2", "", ConsultReason::Plan, None, Some(first.id)).unwrap();
        assert_eq!(next.confinement.as_deref(), Some("app_enforced"));
    }

    fn kimi_then(next: Agent) -> TeamSettings {
        TeamSettings { primary: Agent::Claude, advisor: None, workers: vec![Agent::Kimi, next], designer: None }
    }

    fn except_kimi(agent: Agent) -> bool {
        agent != Agent::Kimi
    }

    #[test]
    fn a_worker_that_cannot_take_a_project_is_passed_over() {
        let harness = Harness::new(kimi_then(Agent::Codex));
        let bridge = harness.bridge(Agent::Claude, &[]).limited_to(Arc::new(except_kimi));
        assert_eq!(bridge.delegate(harness.delegate("x")).unwrap().provider, "codex-official");
        let text_only = DelegateRequest { brief: "x", ..Default::default() };
        assert_eq!(bridge.delegate(text_only).unwrap().provider, "kimi-official", "only project work is affected");
    }

    #[test]
    fn a_busy_worker_that_could_take_the_project_is_waited_for() {
        let harness = Harness::new(kimi_then(Agent::Codex));
        let bridge = harness.bridge(Agent::Claude, &[]).limited_to(Arc::new(except_kimi));
        let _held = harness.engine.lock_worker(Agent::Codex, None).unwrap();
        let error = bridge.delegate(harness.delegate("x")).err().expect("must refuse").to_string();
        assert!(error.contains("busy"), "{error}");
    }

    #[test]
    fn when_no_worker_can_take_the_project_the_real_refusal_is_recorded() {
        let harness = Harness::new(kimi_then(Agent::Codex));
        let worker: WorkerFn = Arc::new(|_, _| Err(Error::invalid("Project editing is off for this worker.")));
        let bridge = Bridge::with_doubles(harness.engine.clone(), Some(Agent::Claude), worker, Arc::new(|_| true)).limited_to(Arc::new(|_| false));
        let error = bridge.delegate(harness.delegate("x")).err().expect("must be refused").to_string();
        assert!(error.contains("Project editing is off"), "{error}");
        assert_eq!(harness.last_job().status, "failed");
    }

    #[test]
    fn a_stopped_text_only_job_keeps_its_limit() {
        let harness = Harness::new(team());
        let request = DelegateRequest { brief: "x", ..Default::default() };
        let result = harness.failing_bridge(|| Error::Stopped).delegate(request).unwrap();
        assert_eq!(result.status, "cancelled");
        assert_eq!(result.confinement.as_deref(), Some("landlock_git_monitored"));
    }

    #[test]
    fn a_refusal_before_launch_is_a_failed_job_with_nothing_to_review() {
        let harness = Harness::new(team());
        let worker: WorkerFn = Arc::new(|_, _| Err(Error::invalid("Project editing is off for this worker.")));
        let bridge = Bridge::with_doubles(harness.engine.clone(), Some(Agent::Claude), worker, Arc::new(|_| true));
        let error = bridge.delegate(harness.delegate("x")).err().expect("must be refused").to_string();
        assert!(!error.contains("partial edits"), "{error}");
        let job = harness.last_job();
        assert_eq!(job.status, "failed");
        assert!(!job.review_required);
        assert!(job.finished.is_some());
    }

    #[test]
    fn data_cannot_be_removed_while_any_kind_of_worker_runs() {
        let harness = Harness::new(team());
        let engine = harness.engine.clone();
        let worker: WorkerFn = Arc::new(move |_, _| {
            assert!(engine.lock_job().is_err(), "the job must hold the data lock while its worker runs");
            Err(Error::invalid("Nothing to do."))
        });
        let bridge = Bridge::with_doubles(harness.engine.clone(), Some(Agent::Claude), worker, Arc::new(|_| true));
        assert!(bridge.delegate(harness.delegate("x")).is_err());
        assert!(harness.engine.lock_job().is_ok(), "the lock must be released when the job ends");
    }

    fn abandoned_job(harness: &Harness, worker: Agent, age: i64) -> Uuid {
        let job = TeamJob { started: Utc::now() - chrono::Duration::seconds(age), ..TeamJob::new(Some(Agent::Claude), worker, "t") };
        TeamJobLog::new(&harness.engine.root).save(&job).unwrap();
        job.id
    }

    #[test]
    fn startup_closes_jobs_of_dead_engines_and_leaves_live_ones() {
        let harness = Harness::new(team());
        let log = TeamJobLog::new(&harness.engine.root);
        let dead = abandoned_job(&harness, Agent::Kimi, 600);
        let starting = abandoned_job(&harness, Agent::Kimi, 1);
        let live = abandoned_job(&harness, Agent::Deepseek, 600);
        let held = harness.engine.lock_worker(Agent::Deepseek, None).unwrap();
        assert_eq!(harness.bridge(Agent::Claude, &[]).mark_interrupted_jobs().unwrap(), 1);
        drop(held);
        assert_eq!(log.get(dead).unwrap().unwrap().status, "interrupted");
        assert_eq!(log.get(starting).unwrap().unwrap().status, "running", "may not hold its lock yet");
        assert_eq!(log.get(live).unwrap().unwrap().status, "running", "its worker lock is held");
    }

    #[test]
    fn a_worker_cannot_be_used_without_an_approved_project() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]);
        let other = harness.project.parent().unwrap().join("unapproved");
        std::fs::create_dir_all(&other).unwrap();
        let request = DelegateRequest { brief: "x", cwd: other.to_str(), ..Default::default() };
        assert!(bridge.delegate(request).is_err());
        assert!(harness.calls.lock().unwrap().is_empty());
    }

    #[test]
    fn only_the_configured_primary_can_use_the_team() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Codex, &[]);
        assert!(bridge.delegate(harness.delegate("x")).is_err());
    }

    #[test]
    fn project_work_waits_for_a_consultation_when_the_policy_requires_one() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]).not_yet_consulted();
        let refused = bridge.delegate(harness.delegate("x")).err().expect("must ask for a consultation").to_string();
        assert!(refused.contains("consult"), "{refused}");
        assert!(harness.calls.lock().unwrap().is_empty());
        bridge.consult("Is the plan sound?", "", ConsultReason::Plan, None, None).unwrap();
        assert!(bridge.delegate(harness.delegate("x")).is_ok());
    }

    #[test]
    fn a_failed_consultation_does_not_block_the_work() {
        let harness = Harness::new(team());
        let advisor = team().advisor.unwrap();
        let bridge = harness.bridge(Agent::Claude, &[advisor]).not_yet_consulted();
        assert!(bridge.consult("Is the plan sound?", "", ConsultReason::Plan, None, None).is_err());
        assert!(bridge.delegate(harness.delegate("x")).is_ok());
    }

    #[test]
    fn only_project_work_under_an_important_policy_needs_a_consultation() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]).not_yet_consulted();
        let text_only = DelegateRequest { brief: "x", ..Default::default() };
        assert!(bridge.delegate(text_only).is_ok());
        let mut state = WorkshopStore::new(&harness.engine.root).load().unwrap();
        state.advisors.mode = AdvisorMode::OnRequest;
        WorkshopStore::new(&harness.engine.root).save(&state).unwrap();
        assert!(bridge.delegate(harness.delegate("x")).is_ok());
    }

    #[test]
    fn advisor_policy_is_enforced() {
        let harness = Harness::new(team());
        let mut state = WorkshopStore::new(&harness.engine.root).load().unwrap();
        state.advisors.mode = AdvisorMode::OnRequest;
        WorkshopStore::new(&harness.engine.root).save(&state).unwrap();
        let bridge = harness.bridge(Agent::Claude, &[]);
        assert!(bridge.consult("q", "", ConsultReason::Plan, None, None).is_err());
        assert!(bridge.consult("q", "", ConsultReason::UserRequest, None, None).is_ok());
        state.advisors.mode = AdvisorMode::Off;
        WorkshopStore::new(&harness.engine.root).save(&state).unwrap();
        assert!(bridge.consult("q", "", ConsultReason::UserRequest, None, None).is_err());
    }

    #[test]
    fn consultation_rounds_stop_at_the_limit() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]);
        let first = bridge.consult("q", "", ConsultReason::Plan, None, None).unwrap();
        bridge.consult("q2", "", ConsultReason::Plan, None, Some(first.id)).unwrap();
        bridge.consult("q3", "", ConsultReason::Plan, None, Some(first.id)).unwrap();
        assert!(bridge.consult("q4", "", ConsultReason::Plan, None, Some(first.id)).is_err());
    }

    #[test]
    fn review_rejects_empty_evidence_and_other_primaries() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[]);
        let result = bridge.delegate(harness.delegate("x")).unwrap();
        assert!(bridge.review(result.job_id, ReviewDecision::Accepted, "s", "  ", None).is_err());
        assert!(harness.bridge(Agent::Codex, &[]).review(result.job_id, ReviewDecision::Accepted, "s", "v", None).is_err());
    }

    #[test]
    fn status_reports_the_roster_schema() {
        let harness = Harness::new(team());
        let status = serde_json::to_value(harness.bridge(Agent::Claude, &[]).status().unwrap()).unwrap();
        assert_eq!(status["schema"], "delegate-relay.availability.v1");
        assert_eq!(status["team"]["primary"], "claude");
        assert_eq!(status["providers"]["deepseek-official"]["billing"], "provider_account");
        assert_eq!(status["advisor"]["seats"][0]["provider"], "codex-official");
    }

    #[test]
    fn an_unknown_task_kind_counts_as_general() {
        let harness = Harness::new(team());
        let request = DelegateRequest { brief: "x", cwd: harness.project.to_str(), kind: Some("bugfix"), ..Default::default() };
        assert!(harness.bridge(Agent::Claude, &[]).delegate(request).is_ok());
        assert_eq!(harness.last_job().kind.as_deref(), None);
    }

    #[test]
    fn a_paid_worker_gets_nothing_until_the_user_says_yes() {
        let harness = Harness::new(team());
        let bridge = harness.bridge(Agent::Claude, &[Agent::Kimi]);
        for provider in [None, Some("deepseek-official")] {
            let error = bridge.delegate(DelegateRequest { provider, ..harness.delegate("x") }).err().expect("must refuse").to_string();
            assert!(error.contains("bills per use") && error.contains("No request was sent"), "{error}");
        }
        assert!(harness.calls.lock().unwrap().is_empty());
        harness.change(|state| state.allow_paid_workers = Some(true));
        assert_eq!(bridge.delegate(harness.delegate("x")).unwrap().provider, "deepseek-official");
    }

    #[test]
    fn design_work_goes_to_the_design_advisor_or_waits() {
        let harness = Harness::new(TeamSettings { designer: Some(Agent::Gemini), ..kimi_then(Agent::Codex) });
        let bridge = harness.bridge(Agent::Claude, &[]);
        let design = |provider| DelegateRequest { kind: Some("design"), provider, ..harness.delegate("Draw it") };
        assert_eq!(bridge.delegate(design(None)).unwrap().provider, "gemini-official");
        assert_eq!(bridge.delegate(harness.delegate("x")).unwrap().provider, "kimi-official");
        assert!(bridge.delegate(design(Some("kimi-official"))).err().unwrap().to_string().contains("design advisor"));
        let error = harness.bridge(Agent::Claude, &[Agent::Gemini]).delegate(design(None)).err().unwrap().to_string();
        assert!(error.contains("Do not design it yourself"), "{error}");
    }

    #[test]
    fn the_relay_names_everyone_who_would_take_over() {
        let harness = Harness::new(kimi_then(Agent::Codex));
        assert_eq!(harness.bridge(Agent::Claude, &[]).relay("code").0, [Agent::Kimi, Agent::Codex]);
        assert_eq!(harness.bridge(Agent::Claude, &[Agent::Kimi]).relay("code").0, [Agent::Codex]);
        let (nobody, why) = harness.bridge(Agent::Claude, &[Agent::Kimi, Agent::Codex]).relay("code");
        assert!(nobody.is_empty() && why.contains("No request was sent"), "{why}");
    }
}
