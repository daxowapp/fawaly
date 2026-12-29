//! Gives the parts of saved work to the team until they are done, in one process of its own
//! for the whole computer. It needs no conversation and no window.

use crate::bridge::{Bridge, Standing};
use crate::changes::LISTED;
use crate::engine::Engine;
use crate::log::TeamJobLog;
use crate::long_work::*;
use crate::model::*;
use crate::store::WorkshopStore;
use crate::system_state;
use crate::team_work::{Control, DelegateResult, Handover, Outcome, WorkOrder};
use crate::{Error, Result};
use chrono::{DateTime, Utc};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs::File;
use std::path::PathBuf;
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::{Duration, SystemTime};
use uuid::Uuid;

/// Kimi Code's rules keep its plans for interactive use and name scripted batches as
/// what they are not for. The user's account is not this app's to risk.
pub fn plan_allows_it(agent: Agent) -> bool {
    agent != Agent::Kimi
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Choice {
    Worker(Agent),
    Wait(LongWait),
    /// Everyone who could do it already failed at it.
    Exhausted,
}

impl Engine {
    /// Held by the one process that does long work. None while another one has it.
    pub fn lock_long_work(&self) -> Result<Option<File>> {
        match self.lock_work(&self.root.join("work-locks").join("long-work.lock"), Error::busy("Long work is already running.")) {
            Ok(lock) => Ok(Some(lock)),
            Err(error) if error.is_busy() => Ok(None),
            Err(error) => Err(error),
        }
    }
}

impl Bridge {
    /// Who does this part now. Unlike a task the primary waits for, long work outlasts a
    /// used-up plan, so a worker that rests is waited for however long that takes.
    pub fn choose_for_long_work(&self, order: &WorkOrder, state: &WorkshopState, taken: &BTreeSet<Agent>) -> Result<Choice> {
        let Some(team) = &state.team else { return Ok(Choice::Wait(LongWait::new(WaitReason::Workers))) };
        let policy = state.delegation_policy.clone().unwrap_or_default();
        let mut pool: Vec<Agent> = policy.workers(order.kind.as_deref(), team).into_iter().filter(|agent| plan_allows_it(*agent)).collect();
        if order.workspace.is_some() {
            // One that this system cannot keep inside a project would only be refused later.
            let fit: Vec<Agent> = pool.iter().copied().filter(|agent| (self.takes_project)(*agent)).collect();
            if !fit.is_empty() {
                pool = fit;
            }
        }
        let left: Vec<Agent> = pool.iter().copied().filter(|agent| !order.tried.contains(agent)).collect();
        if left.is_empty() && !pool.is_empty() {
            return Ok(Choice::Exhausted);
        }
        let standings: Vec<(Agent, Standing)> = left.into_iter().map(|agent| (agent, self.standing(agent, state).unwrap_or(Standing::NotConnected))).collect();
        let free: Vec<Agent> = standings.iter().filter(|(agent, standing)| *standing == Standing::Ready && !taken.contains(agent) && !self.engine.is_working(*agent)).map(|(agent, _)| *agent).collect();
        // The user's order, except that one that just failed goes after the others.
        if let Some(agent) = free.iter().find(|agent| self.engine.cooldown(**agent).is_none()).or(free.first()) {
            return Ok(Choice::Worker(*agent));
        }
        if standings.iter().any(|(_, standing)| *standing == Standing::Ready) {
            return Ok(Choice::Wait(LongWait::new(WaitReason::Busy)));
        }
        let back = standings.iter().filter_map(|(agent, standing)| match standing {
            Standing::Resting => Some(self.engine.cooldown(*agent).map_or_else(Utc::now, |rest| rest.until)),
            // The app's own daily limit starts again with the next UTC day.
            Standing::LimitReached => DateTime::from_timestamp((Utc::now().timestamp() / 86_400 + 1) * 86_400, 0),
            _ => None,
        });
        if let Some(first) = back.min() {
            return Ok(Choice::Wait(LongWait::until(WaitReason::Limits, first)));
        }
        Ok(if order.tried.is_empty() { Choice::Wait(LongWait::new(WaitReason::Workers)) } else { Choice::Exhausted })
    }
}

type Check = Arc<dyn Fn() -> bool + Send + Sync>;
type Key = (Uuid, usize);

struct Active {
    work: LongWork,
    part: LongPart,
    agent: Agent,
}

struct Ended {
    key: Key,
    order: WorkOrder,
    outcome: Result<Outcome>,
    slept: bool,
}

const ROUNDS: u32 = 3;

pub struct LongWorkRunner {
    pub engine: Engine,
    pub bridge: Arc<dyn Fn(Agent) -> Bridge + Send + Sync>,
    pub online: Check,
    /// The app was updated under this process, so the new version should take over.
    pub replaced: Check,
    pub tick: Duration,
    /// How long a part rests after the whole team failed at it, once, then twice as long.
    pub rest: chrono::Duration,
}

impl LongWorkRunner {
    pub fn new(engine: Engine) -> Self {
        let program = crate::client_link::launcher_path(&engine);
        let first = system_state::identity(&program);
        let for_bridge = engine.clone();
        Self {
            engine,
            bridge: Arc::new(move |primary| Bridge::new(for_bridge.clone(), Some(primary))),
            online: Arc::new(system_state::online),
            replaced: Arc::new(move || system_state::identity(&program) != first),
            tick: Duration::from_secs(2),
            rest: chrono::Duration::minutes(10),
        }
    }

    fn store(&self) -> LongWorkStore {
        LongWorkStore::new(&self.engine.root)
    }

    /// False when another process already does it.
    pub fn run(&self) -> Result<bool> {
        let mut mine = false;
        loop {
            let Some(_lock) = self.engine.lock_long_work()? else { return Ok(mine) };
            mine = true;
            let primary = WorkshopStore::new(&self.engine.root).load()?.team.map_or(Agent::Claude, |team| team.primary);
            self.store().recover(&(self.bridge)(primary))?;
            let leaving = self.serve();
            system_state::keep_awake(false);
            // Work saved while the lock was still held here would otherwise start with nobody.
            if leaving? || self.store().open()?.is_empty() {
                return Ok(true);
            }
        }
    }

    /// True when it ended early to make room for a newer version of the app.
    fn serve(&self) -> Result<bool> {
        let control = Control::default();
        std::thread::scope(|threads| {
            let (send, ended) = channel();
            let result = self.hand_out(threads, &send, &ended, &control);
            if result.is_err() {
                control.cancel(&self.engine);
            }
            result
        })
    }

    fn hand_out<'scope, 'all: 'scope>(&'all self, threads: &'scope std::thread::Scope<'scope, 'all>, send: &Sender<Ended>, ended: &Receiver<Ended>, control: &'all Control) -> Result<bool> {
        let store = self.store();
        let mut active: HashMap<Key, Active> = HashMap::new();
        let mut projects: HashMap<PathBuf, File> = HashMap::new();
        let (mut offline, mut leaving) = (false, false);
        loop {
            let open = store.open()?;
            leaving = leaving || (self.replaced)() || crate::process::CANCELLED.load(std::sync::atomic::Ordering::SeqCst);
            if active.is_empty() && (open.is_empty() || leaving) {
                return Ok(leaving);
            }
            // A computer that waits for its user may sleep. One that waits for a plan may not,
            // because nobody would be there to wake it.
            system_state::keep_awake(!active.is_empty() || open.iter().any(|work| !work.waiting.as_ref().is_some_and(LongWait::needs_user)));
            self.stop_what_the_user_stopped(&active, &open)?;
            offline = offline && !(self.online)();
            // A plan that is over its limit takes minutes to say so in a part, and a moment here.
            if let (false, false, Some(work)) = (leaving, offline, open.first()) {
                (self.bridge)(work.primary).settle_rests();
            }
            let mut taken = BTreeSet::new();
            for work in open.iter().filter(|_| !leaving) {
                // Two pieces of long work in one project could change the same files.
                if work.workspace.as_ref().is_some_and(|workspace| !taken.insert(workspace.clone())) {
                    self.note(work, Some(LongWait::new(WaitReason::Project)))?;
                    continue;
                }
                if offline {
                    self.note(work, Some(LongWait::new(WaitReason::Offline)))?;
                    continue;
                }
                for (key, mut order) in self.next(work, &mut active, &mut projects)? {
                    let started = &active[&key];
                    let (agent, bridge) = (started.agent, (self.bridge)(started.work.primary));
                    let send = send.clone();
                    threads.spawn(move || {
                        let (begun, clock) = (SystemTime::now(), system_state::awake_time());
                        let outcome = bridge.attempt_safely(&mut order, agent, control);
                        let passed = begun.elapsed().unwrap_or_default();
                        let awake = system_state::awake_time().saturating_sub(clock);
                        let _ = send.send(Ended { key, order, outcome, slept: passed.saturating_sub(awake) > Duration::from_secs(20) });
                    });
                }
            }
            // While everyone waits, looking less often is soon enough.
            let pause = if active.is_empty() { self.tick * 5 } else { self.tick };
            let end = match ended.recv_timeout(pause) {
                Ok(end) => end,
                Err(RecvTimeoutError::Timeout) => continue,
                Err(RecvTimeoutError::Disconnected) => return Ok(leaving),
            };
            let Some(mut done) = active.remove(&end.key) else { continue };
            match end.outcome {
                Ok(outcome) => self.settle(done, &end.order, outcome, end.slept, &mut offline)?,
                // The app could not even keep its own record of the job.
                Err(error) => {
                    self.rest(&mut done.part, Some(error.to_string()));
                    store.save(&done.part, end.key.0)?;
                }
            }
            projects.retain(|path, _| active.values().any(|other| other.work.workspace.as_ref() == Some(path)));
        }
    }

    // Handing out

    /// The parts of this work that start now. Finishes the work when none is left.
    fn next(&self, work: &LongWork, active: &mut HashMap<Key, Active>, projects: &mut HashMap<PathBuf, File>) -> Result<Vec<(Key, WorkOrder)>> {
        let store = self.store();
        let state = WorkshopStore::new(&self.engine.root).load()?;
        let progress = store.progress(work.id, Utc::now())?;
        let stuck = work.in_order && progress.running == 0 && progress.failed + progress.skipped > 0;
        if progress.waiting == 0 || stuck {
            if progress.running == 0 {
                store.advance(work.id, &[LongState::Running], LongState::Finished)?;
            }
            return Ok(Vec::new());
        }
        if work.workspace.as_ref().is_some_and(|path| self.engine.approved_workspace(&path.to_string_lossy()).is_err()) {
            self.note(work, Some(LongWait::new(WaitReason::Access)).filter(|_| progress.running == 0))?;
            return Ok(Vec::new());
        }
        // Whoever is the primary now looks after the work of the one before.
        let mut work = work.clone();
        work.primary = state.team.as_ref().map_or(work.primary, |team| team.primary);
        let bridge = (self.bridge)(work.primary);
        let one_at_a_time = state.delegation_policy.as_ref().is_some_and(|policy| policy.one_at_a_time);
        let mut started = Vec::new();
        let mut wait: Option<LongWait> = None;
        // Parts alike in what they need wait alike, so each kind is looked up once.
        let mut waits: BTreeMap<(Option<String>, Vec<Agent>), LongWait> = BTreeMap::new();
        for mut part in store.parts(work.id, Some(PartStatus::Waiting), 1, if work.in_order { 1 } else { 200 })? {
            if (one_at_a_time && !active.is_empty()) || (work.in_order && active.keys().any(|key| key.0 == work.id)) {
                break;
            }
            if let Some(retry) = part.retry_at.filter(|retry| *retry > Utc::now()) {
                wait = wait.or(Some(LongWait::until(WaitReason::Retry, retry)));
                continue;
            }
            let alike = (part.kind.clone(), part.tried.clone());
            if let Some(known) = waits.get(&alike) {
                wait = Some(known.clone());
                continue;
            }
            let mut order = work.order(&part, progress.total);
            match bridge.choose_for_long_work(&order, &state, &active.values().map(|other| other.agent).collect())? {
                Choice::Wait(reason) => {
                    waits.insert(alike, reason.clone());
                    wait = Some(reason);
                }
                Choice::Exhausted => {
                    self.rest(&mut part, None);
                    store.save(&part, work.id)?;
                }
                Choice::Worker(agent) => {
                    if let Some(path) = work.workspace.as_ref().filter(|path| !projects.contains_key(*path)) {
                        let Ok(lock) = self.engine.lock_project(path) else {
                            wait = Some(LongWait::new(WaitReason::Project));
                            break;
                        };
                        projects.insert(path.clone(), lock);
                    }
                    part.status = PartStatus::Running;
                    part.worker = Some(agent);
                    part.started = part.started.or(Some(Utc::now()));
                    store.save(&part, work.id)?;
                    order.interrupted = part.interrupted;
                    let key = (work.id, part.number);
                    active.insert(key, Active { work: work.clone(), part, agent });
                    started.push((key, order));
                }
            }
        }
        let busy = active.keys().any(|key| key.0 == work.id);
        self.note(&work, wait.filter(|_| !busy))?;
        Ok(started)
    }

    fn note(&self, work: &LongWork, wait: Option<LongWait>) -> Result<()> {
        if work.waiting == wait { Ok(()) } else { self.store().note(work.id, wait.as_ref()) }
    }

    fn stop_what_the_user_stopped(&self, active: &HashMap<Key, Active>, open: &[LongWork]) -> Result<()> {
        let closed: BTreeSet<Uuid> = active.keys().map(|key| key.0).filter(|id| !open.iter().any(|work| work.id == *id)).collect();
        let mut stopped = BTreeSet::new();
        for id in closed {
            if self.store().work(id)?.is_some_and(|work| work.state == LongState::Stopped) {
                stopped.insert(id);
            }
        }
        if stopped.is_empty() {
            return Ok(());
        }
        for job in TeamJobLog::new(&self.engine.root).running()?.iter().filter(|job| job.part.is_some_and(|part| stopped.contains(&part.batch))) {
            let _ = self.engine.stop_now(job.id);
        }
        Ok(())
    }

    // What came of a part

    fn settle(&self, done: Active, order: &WorkOrder, outcome: Outcome, slept: bool, offline: &mut bool) -> Result<()> {
        let Active { work, mut part, agent } = done;
        part.status = PartStatus::Waiting;
        part.touched = order.touched.iter().take(LISTED).cloned().collect();
        match outcome {
            Outcome::Done(result) => {
                take(&mut part, result);
                if work.workspace.is_some() {
                    // The last worker's own list leaves out what those before it had finished, also
                    // the one whose record was lost with the process that kept it.
                    let mut all: BTreeSet<String> = part.touched.iter().cloned().chain(part.changed_files.take().unwrap_or_default()).collect();
                    if part.interrupted {
                        all.extend(written(&part, &work));
                    }
                    part.changed_files = Some(all.into_iter().take(LISTED).collect());
                }
                part.status = PartStatus::Done;
                part.finished = Some(Utc::now());
                part.interrupted = false;
            }
            Outcome::Stopped(result) => {
                take(&mut part, result);
                // Stopped with all of the work, or with this computer, it waits. Stopped alone, it is not wanted.
                let closing = crate::process::CANCELLED.load(std::sync::atomic::Ordering::SeqCst);
                if !closing && self.store().work(work.id)?.is_some_and(|work| work.state == LongState::Running) {
                    part.status = PartStatus::Skipped;
                } else {
                    part.interrupted = true;
                }
            }
            Outcome::Unfinished(_, error) if error.is_busy() => {}
            Outcome::Unfinished(result, _) => {
                take(&mut part, result);
                part.handovers = order.handovers.iter().skip(order.handovers.len().saturating_sub(10)).cloned().collect();
                part.tried = order.tried.iter().copied().collect();
                // A used-up plan, a sleeping computer or a lost connection says nothing about whether
                // this worker can do the part.
                let refused = self.engine.cooldown(agent).is_some_and(|rest| rest.refused());
                if !refused && !slept {
                    *offline = !(self.online)();
                }
                if refused || slept || *offline {
                    part.tried.retain(|tried| *tried != agent);
                }
            }
        }
        self.store().save(&part, work.id)
    }

    /// The whole team had it. It gets another turn later, and in the end the user is told.
    fn rest(&self, part: &mut LongPart, because: Option<String>) {
        part.rounds += 1;
        let why: Vec<String> = part.handovers.iter().map(Handover::text).collect();
        part.result = because.or(if why.is_empty() { part.result.take() } else { Some(why.join(" ")) });
        part.interrupted = part.interrupted || !part.touched.is_empty();
        part.tried.clear();
        part.handovers.clear();
        if part.rounds >= ROUNDS {
            part.status = PartStatus::Failed;
            part.finished = Some(Utc::now());
        } else {
            part.status = PartStatus::Waiting;
            part.retry_at = Some(Utc::now() + self.rest * part.rounds as i32);
        }
    }
}

fn take(part: &mut LongPart, result: DelegateResult) {
    part.result = Some(result.final_message);
    part.changed_files = result.changed_files;
    part.job = Some(result.job_id);
}

/// The part's own files that were written since it was first handed out.
fn written(part: &LongPart, work: &LongWork) -> Vec<String> {
    let (Some(workspace), Some(started)) = (&work.workspace, part.started) else { return Vec::new() };
    let newer = |path: &String| std::fs::metadata(workspace.join(path)).and_then(|info| info.modified()).is_ok_and(|changed| DateTime::<Utc>::from(changed) >= started);
    part.files.iter().flatten().filter(|path| newer(path)).cloned().collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::team_work::BatchPart;
    use crate::testing::{answered, Harness};
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::Mutex;

    const SPENT: &str = "The worker stopped: You've reached your 5-hour usage limit.";

    fn crew(workers: &[Agent]) -> Harness {
        Harness::new(TeamSettings { primary: Agent::Claude, advisor: None, designer: None, workers: workers.to_vec() })
    }

    fn runner(harness: &Harness, bridge: Bridge) -> LongWorkRunner {
        LongWorkRunner {
            bridge: Arc::new(move |_| bridge.clone()),
            online: Arc::new(|| true),
            replaced: Arc::new(|| false),
            tick: Duration::from_millis(20),
            rest: chrono::Duration::milliseconds(20),
            ..LongWorkRunner::new(harness.engine.clone())
        }
    }

    fn save(harness: &Harness, briefs: &[&str], change: impl Fn(&mut LongRequest)) -> Uuid {
        let tasks = briefs.iter().map(|brief| BatchPart { brief: brief.to_string(), ..Default::default() }).collect();
        let mut request = LongRequest { title: Some("Texts".into()), tasks, timeout: Some(60), ..Default::default() };
        change(&mut request);
        harness.bridge(Agent::Claude, &[]).start_long_work(request).unwrap().work_id
    }

    fn store(harness: &Harness) -> LongWorkStore {
        LongWorkStore::new(&harness.engine.root)
    }

    #[test]
    fn long_work_is_done_without_a_conversation_and_every_part_once() {
        let harness = crew(&[Agent::Codex, Agent::Gemini]);
        let id = save(&harness, &["a", "b", "c", "d", "e"], |request| request.instructions = Some("Be brief.".into()));
        let count = Arc::new(AtomicUsize::new(0));
        let counted = count.clone();
        let bridge = harness.with_worker(move |_, task| {
            assert!(task.prompt.starts_with("Be brief.\n\n"));
            counted.fetch_add(1, Ordering::SeqCst);
            answered(Ok("done"))
        });
        assert!(runner(&harness, bridge.clone()).run().unwrap());
        let progress = store(&harness).progress(id, Utc::now()).unwrap();
        assert_eq!((progress.done, count.load(Ordering::SeqCst)), (5, 5));
        assert_eq!(store(&harness).work(id).unwrap().unwrap().state, LongState::Finished);
        let report = bridge.long_work(Some(id), LongAction::Status, 1).unwrap().remove(0);
        assert_eq!(report.parts.unwrap().len(), 5);
        assert_eq!(bridge.review_long_work(id, ReviewDecision::Accepted, "read them", "all five", None).unwrap(), 5);
        assert_eq!(bridge.review_long_work(id, ReviewDecision::Accepted, "read them", "all five", None).unwrap(), 0);
        // More parts set it going again, and nothing is done twice.
        let more = LongRequest { work_id: Some(id), tasks: vec![BatchPart { brief: "f".into(), ..Default::default() }], ..Default::default() };
        assert_eq!(bridge.start_long_work(more).unwrap().state, LongState::Running);
        runner(&harness, bridge).run().unwrap();
        assert_eq!(count.load(Ordering::SeqCst), 6);
    }

    #[test]
    fn what_was_under_way_at_a_crash_starts_again_and_the_rest_is_kept() {
        let harness = crew(&[Agent::Codex]);
        let id = save(&harness, &["a", "b"], |request| {
            request.cwd = harness.project.to_str().map(str::to_string);
            request.tasks[1].files = Some(vec!["b.txt".into()]);
        });
        let mut parts = store(&harness).all_parts(id, None).unwrap();
        parts[0].status = PartStatus::Done;
        parts[1].status = PartStatus::Running;
        parts[1].started = Some(Utc::now() - chrono::Duration::seconds(5));
        parts.iter().for_each(|part| store(&harness).save(part, id).unwrap());
        let job = TeamJob { part: Some(JobPart { batch: id, number: 2, of: 2 }), ..TeamJob::new(Some(Agent::Claude), Agent::Codex, "b") };
        TeamJobLog::new(&harness.engine.root).save(&job).unwrap();
        std::fs::write(harness.project.join("b.txt"), "written before the crash").unwrap();
        let bridge = harness.with_worker(|_, task| {
            assert!(task.prompt.starts_with('b') && task.prompt.contains("interrupted"), "{}", task.prompt);
            answered(Ok("done"))
        });
        runner(&harness, bridge).run().unwrap();
        assert_eq!(TeamJobLog::new(&harness.engine.root).get(job.id).unwrap().unwrap().status, "interrupted");
        let part = store(&harness).parts(id, None, 2, 1).unwrap().remove(0);
        assert_eq!((part.status, part.changed_files), (PartStatus::Done, Some(vec!["b.txt".to_string()])));
    }

    #[test]
    fn when_everyone_reached_a_limit_the_work_waits_and_then_goes_on() {
        let harness = crew(&[Agent::Codex]);
        let id = save(&harness, &["a"], |_| {});
        let spent = Arc::new(AtomicBool::new(true));
        let still = spent.clone();
        let bridge = harness.with_worker(move |_, _| if still.load(Ordering::SeqCst) { answered(Err(Error::invalid(SPENT))) } else { answered(Ok("done")) });
        let working = runner(&harness, bridge);
        let store = store(&harness);
        std::thread::scope(|threads| {
            let run = threads.spawn(|| working.run().unwrap());
            let deadline = std::time::Instant::now() + Duration::from_secs(20);
            while store.work(id).unwrap().unwrap().waiting.is_none() {
                assert!(std::time::Instant::now() < deadline, "it never said what it waits for");
                std::thread::sleep(Duration::from_millis(10));
            }
            assert_eq!(store.work(id).unwrap().unwrap().waiting.unwrap().reason, WaitReason::Limits);
            assert!(!run.is_finished());
            spent.store(false, Ordering::SeqCst);
            harness.engine.forget_cooldown(Agent::Codex);
            assert!(run.join().unwrap());
        });
        assert_eq!(store.progress(id, Utc::now()).unwrap().done, 1);
    }

    #[test]
    fn a_part_nobody_can_do_is_reported_and_given_out_again_on_retry() {
        let harness = crew(&[Agent::Codex, Agent::Gemini]);
        let id = save(&harness, &["good", "bad"], |_| {});
        let tries = Arc::new(AtomicUsize::new(0));
        let tried = tries.clone();
        let bridge = harness.with_worker(move |_, task| {
            if task.prompt.starts_with("bad") {
                tried.fetch_add(1, Ordering::SeqCst);
                return answered(Err(Error::invalid("cannot")));
            }
            answered(Ok("done"))
        });
        runner(&harness, bridge.clone()).run().unwrap();
        let progress = store(&harness).progress(id, Utc::now()).unwrap();
        assert_eq!((progress.done, progress.failed), (1, 1));
        assert_eq!(tries.load(Ordering::SeqCst), 6, "both had it three times");
        let status = &LongWorkStatus::current(&harness.engine, false).unwrap()[0];
        assert_eq!((status.label.as_str(), status.summary.as_str()), ("Ended with gaps", "1 of 2 done · 1 did not work out"));
        bridge.change_long_work(id, LongAction::Retry).unwrap();
        assert_eq!(store(&harness).work(id).unwrap().unwrap().state, LongState::Running);
        assert!(bridge.change_long_work(id, LongAction::Resume).unwrap_err().to_string().contains("is running"));
    }

    #[test]
    fn a_lost_connection_is_nobodys_fault() {
        let harness = crew(&[Agent::Codex]);
        let id = save(&harness, &["a"], |_| {});
        let online = Arc::new(AtomicUsize::new(0));
        let looked = online.clone();
        let first = Arc::new(AtomicBool::new(true));
        let bridge = harness.with_worker(move |_, _| if first.swap(false, Ordering::SeqCst) { answered(Err(Error::invalid("no route to host"))) } else { answered(Ok("done")) });
        let mut working = runner(&harness, bridge);
        working.online = Arc::new(move || looked.fetch_add(1, Ordering::SeqCst) > 2);
        working.run().unwrap();
        let part = store(&harness).all_parts(id, None).unwrap().remove(0);
        assert_eq!((part.status, part.rounds), (PartStatus::Done, 0));
    }

    #[test]
    fn parts_in_order_stay_in_order_and_only_one_process_works() {
        let harness = crew(&[Agent::Codex, Agent::Gemini]);
        save(&harness, &["1", "2", "3"], |request| request.in_order = true);
        let seen = Arc::new(Mutex::new(String::new()));
        let (order, engine) = (seen.clone(), harness.engine.clone());
        let bridge = harness.with_worker(move |_, task| {
            assert!(engine.lock_long_work().unwrap().is_none());
            order.lock().unwrap().push_str(&task.prompt);
            answered(Ok("done"))
        });
        runner(&harness, bridge.clone()).run().unwrap();
        assert_eq!(*seen.lock().unwrap(), "123");
        let _held = harness.engine.lock_long_work().unwrap();
        assert!(!runner(&harness, bridge).run().unwrap());
    }

    #[test]
    fn stopping_ends_the_parts_under_way_and_pausing_lets_them_finish() {
        for (action, state, left) in [(LongAction::Stop, LongState::Stopped, PartStatus::Waiting), (LongAction::Pause, LongState::Paused, PartStatus::Done)] {
            let harness = crew(&[Agent::Codex]);
            let id = save(&harness, &["a", "b"], |_| {});
            let own = Arc::new(Mutex::new(None::<Bridge>));
            let reach = own.clone();
            let bridge = harness.with_worker(move |_, task| {
                reach.lock().unwrap().as_ref().unwrap().change_long_work(id, action).unwrap();
                let deadline = std::time::Instant::now() + Duration::from_secs(if action == LongAction::Stop { 20 } else { 0 });
                while std::time::Instant::now() < deadline {
                    if task.stop_file.as_ref().unwrap().exists() {
                        return answered(Err(Error::Stopped));
                    }
                    std::thread::sleep(Duration::from_millis(5));
                }
                answered(Ok("done"))
            });
            *own.lock().unwrap() = Some(bridge.clone());
            runner(&harness, bridge).run().unwrap();
            assert_eq!(store(&harness).work(id).unwrap().unwrap().state, state);
            let parts = store(&harness).all_parts(id, None).unwrap();
            assert_eq!((parts[0].status, parts[1].status), (left, PartStatus::Waiting));
        }
    }

    #[test]
    fn kimis_plan_is_kept_out_of_long_work() {
        let harness = crew(&[Agent::Kimi]);
        let request = || LongRequest { tasks: vec![BatchPart { brief: "a".into(), ..Default::default() }], ..Default::default() };
        let error = harness.bridge(Agent::Claude, &[]).start_long_work(request()).unwrap_err().to_string();
        assert!(error.contains("Kimi's plan is for interactive use only"), "{error}");
        assert!(harness.bridge(Agent::Codex, &[]).start_long_work(request()).is_err(), "only the primary hands it over");
    }

    #[test]
    fn work_in_a_project_the_user_closed_waits_for_them() {
        let harness = crew(&[Agent::Codex]);
        let id = save(&harness, &["a"], |request| request.cwd = harness.project.to_str().map(str::to_string));
        harness.engine.deny_workspace(harness.project.to_str().unwrap()).unwrap();
        let mut working = runner(&harness, harness.with_worker(|_, _| panic!("nobody may start")));
        let looks = AtomicUsize::new(0);
        working.replaced = Arc::new(move || looks.fetch_add(1, Ordering::SeqCst) > 1);
        working.run().unwrap();
        let status = &LongWorkStatus::current(&harness.engine, true).unwrap()[0];
        assert!(status.needs_user && status.label == "محتاجك" && status.reason == Some(WaitReason::Access), "{status:?}");
        assert_eq!(store(&harness).work(id).unwrap().unwrap().state, LongState::Running);
    }
}
