//! Saved work of many parts that outlives its conversation. It is saved part by part, so
//! closing the client, the app or the computer costs at most the parts under way.

use crate::bridge::{Bridge, Selection};
use crate::client_link::launcher_path;
use crate::copy;
use crate::engine::Engine;
use crate::log::TeamJobLog;
use crate::model::*;
use crate::team_work::{scopes, short_title, BatchPart, Handover, WorkOrder};
use crate::{Error, Result};
use chrono::{DateTime, Duration, Utc};
use rusqlite::{params, Connection, Row, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use uuid::Uuid;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LongState {
    Running,
    Paused,
    Stopped,
    Finished,
}

impl LongState {
    pub fn name(self) -> &'static str {
        match self {
            LongState::Running => "running",
            LongState::Paused => "paused",
            LongState::Stopped => "stopped",
            LongState::Finished => "finished",
        }
    }

    fn from_name(name: &str) -> Self {
        match name {
            "running" => LongState::Running,
            "stopped" => LongState::Stopped,
            "finished" => LongState::Finished,
            _ => LongState::Paused,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LongWork {
    pub id: Uuid,
    pub title: String,
    pub primary: Agent,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<PathBuf>,
    /// Goes before every part, so thousands of parts need not repeat it.
    #[serde(default)]
    pub instructions: String,
    pub timeout: u64,
    #[serde(default)]
    pub in_order: bool,
    pub created: DateTime<Utc>,
    /// These three are columns of their own, because the user changes them while it runs.
    #[serde(skip, default = "running")]
    pub state: LongState,
    #[serde(skip)]
    pub finished: Option<DateTime<Utc>>,
    /// Why nothing is being done right now, if that is so.
    #[serde(skip)]
    pub waiting: Option<LongWait>,
}

fn running() -> LongState {
    LongState::Running
}

impl LongWork {
    pub fn order(&self, part: &LongPart, of: usize) -> WorkOrder {
        WorkOrder {
            brief: if self.instructions.is_empty() { part.brief.clone() } else { format!("{}\n\n{}", self.instructions, part.brief) },
            title: part.title.clone(),
            kind: part.kind.clone(),
            workspace: self.workspace.clone(),
            timeout: self.timeout,
            part: Some(JobPart { batch: self.id, number: part.number, of }),
            files: if self.workspace.is_none() || self.in_order { None } else { Some(part.files.clone().unwrap_or_default()) },
            project_held: self.workspace.is_some(),
            handovers: part.handovers.clone(),
            tried: part.tried.iter().copied().collect(),
            touched: part.touched.clone(),
            ..Default::default()
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum WaitReason {
    /// Every worker that could go on has reached a limit.
    Limits,
    Busy,
    /// The parts that are left were tried by everyone and get another try later.
    Retry,
    Offline,
    /// Another task, or older long work, has the project.
    Project,
    /// The user no longer lets workers change the project.
    Access,
    /// No worker is connected and allowed, which only the user can change.
    Workers,
}

/// What long work is waiting for while no part of it is under way.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LongWait {
    pub reason: WaitReason,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub until: Option<DateTime<Utc>>,
}

impl LongWait {
    pub fn new(reason: WaitReason) -> Self {
        Self { reason, until: None }
    }

    pub fn until(reason: WaitReason, until: DateTime<Utc>) -> Self {
        Self { reason, until: Some(until) }
    }

    pub fn needs_user(&self) -> bool {
        matches!(self.reason, WaitReason::Access | WaitReason::Workers)
    }

    pub fn text(&self, arabic: bool) -> String {
        let around = |ar: &str, en: &str| self.until.map(|until| format!(" {} {}", if arabic { ar } else { en }, copy::moment(until, arabic))).unwrap_or_default();
        match (self.reason, arabic) {
            (WaitReason::Limits, true) => format!("كل اللي يقدر يكمّل وصل لحده. الشغل هيكمّل لوحده{}.", around("حوالي", "")),
            (WaitReason::Limits, false) => format!("Everyone who could go on has reached a limit. Work goes on by itself{}.", around("", "around")),
            (WaitReason::Busy, true) => "الفواعليه مشغولين في مهام تانية.".into(),
            (WaitReason::Busy, false) => "The workers are busy with other tasks.".into(),
            (WaitReason::Retry, true) => format!("الباقي ما خلصش من أول مرة وهيتجرّب تاني{}.", around("الساعة", "")),
            (WaitReason::Retry, false) => format!("What is left did not work out and is tried again{}.", if self.until.is_some() { around("", "at") } else { " later".into() }),
            (WaitReason::Offline, true) => "مفيش إنترنت. الشغل هيكمّل أول ما يرجع.".into(),
            (WaitReason::Offline, false) => "There is no internet. Work goes on when it is back.".into(),
            (WaitReason::Project, true) => "فيه شغل تاني ماسك المشروع دلوقتي.".into(),
            (WaitReason::Project, false) => "Other work has the project right now.".into(),
            (WaitReason::Access, true) => "محتاجك: اسمح للفواعليه يعدّلوا في فولدر المشروع.".into(),
            (WaitReason::Access, false) => "Needs you: allow the workers to change the project folder.".into(),
            (WaitReason::Workers, true) => "محتاجك: مفيش حد من الفريق متوصل ومسموح له يكمّل.".into(),
            (WaitReason::Workers, false) => "Needs you: no worker is connected and allowed to go on.".into(),
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PartStatus {
    #[default]
    Waiting,
    Running,
    Done,
    /// Every worker had it several times and none finished it.
    Failed,
    /// The user stopped its worker.
    Skipped,
}

impl PartStatus {
    pub fn name(self) -> &'static str {
        match self {
            PartStatus::Waiting => "waiting",
            PartStatus::Running => "running",
            PartStatus::Done => "done",
            PartStatus::Failed => "failed",
            PartStatus::Skipped => "skipped",
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct LongPart {
    pub number: usize,
    pub title: String,
    pub brief: String,
    pub kind: Option<String>,
    pub files: Option<Vec<String>>,
    pub status: PartStatus,
    /// It was under way when everything was closed.
    pub interrupted: bool,
    /// How many times the whole team had it without finishing it.
    pub rounds: u32,
    pub retry_at: Option<DateTime<Utc>>,
    pub tried: Vec<Agent>,
    pub handovers: Vec<Handover>,
    pub touched: Vec<String>,
    pub worker: Option<Agent>,
    pub job: Option<Uuid>,
    pub result: Option<String>,
    pub changed_files: Option<Vec<String>>,
    /// When a worker first had it, which tells what was written before an interruption.
    pub started: Option<DateTime<Utc>>,
    pub finished: Option<DateTime<Utc>>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LongProgress {
    pub total: usize,
    pub done: usize,
    pub running: usize,
    pub waiting: usize,
    pub failed: usize,
    pub skipped: usize,
    /// An estimate from how fast the latest parts were finished. None while there is none.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seconds_left: Option<u64>,
}

/// Long work in the same database as the team's jobs. The runner writes the parts, and
/// the app and the primary change only the state.
#[derive(Clone)]
pub struct LongWorkStore {
    root: PathBuf,
}

pub const MOST_PARTS: usize = 10_000;

fn seconds(moment: DateTime<Utc>) -> f64 {
    moment.timestamp_millis() as f64 / 1000.0
}

fn write(connection: &Connection, id: Uuid, part: &LongPart) -> Result<()> {
    connection.execute(
        "INSERT INTO long_parts(work, number, status, finished, payload) VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT(work, number) DO UPDATE SET status = excluded.status, finished = excluded.finished, payload = excluded.payload",
        params![id.to_string(), part.number as i64, part.status.name(), part.finished.map(seconds), serde_json::to_vec(part)?],
    )?;
    Ok(())
}

impl LongWorkStore {
    pub fn new(root: &std::path::Path) -> Self {
        Self { root: root.to_path_buf() }
    }

    fn open_database(&self) -> Result<Connection> {
        let connection = crate::log::open(&self.root)?;
        connection.execute_batch(
            "CREATE TABLE IF NOT EXISTS long_work(id TEXT PRIMARY KEY, created REAL NOT NULL, state TEXT NOT NULL, finished REAL, waiting TEXT, payload BLOB NOT NULL);
             CREATE TABLE IF NOT EXISTS long_parts(work TEXT NOT NULL, number INTEGER NOT NULL, status TEXT NOT NULL, finished REAL, payload BLOB NOT NULL, PRIMARY KEY(work, number));
             CREATE INDEX IF NOT EXISTS long_parts_status ON long_parts(work, status, finished);",
        )?;
        Ok(connection)
    }

    fn transaction<T>(&self, action: impl FnOnce(&Connection) -> Result<T>) -> Result<T> {
        let mut connection = self.open_database()?;
        let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let value = action(&transaction)?;
        transaction.commit()?;
        Ok(value)
    }

    pub fn create(&self, work: &LongWork, parts: &[LongPart]) -> Result<()> {
        self.transaction(|connection| {
            connection.execute(
                "INSERT INTO long_work(id, created, state, payload) VALUES (?1, ?2, ?3, ?4)",
                params![work.id.to_string(), seconds(work.created), work.state.name(), serde_json::to_vec(work)?],
            )?;
            parts.iter().try_for_each(|part| write(connection, work.id, part))
        })
    }

    /// Adds parts to work that exists, and sets it going again if it was finished.
    pub fn append(&self, parts: &[LongPart], id: Uuid) -> Result<()> {
        self.transaction(|connection| {
            parts.iter().try_for_each(|part| write(connection, id, part))?;
            connection.execute("UPDATE long_work SET state = 'running', finished = NULL WHERE id = ?1 AND state = 'finished'", [id.to_string()])?;
            Ok(())
        })
    }

    fn read(row: &Row<'_>) -> rusqlite::Result<Option<LongWork>> {
        let Ok(mut work) = serde_json::from_slice::<LongWork>(&row.get::<_, Vec<u8>>(0)?) else { return Ok(None) };
        work.state = LongState::from_name(&row.get::<_, String>(1)?);
        work.finished = row.get::<_, Option<f64>>(2)?.and_then(|moment| DateTime::from_timestamp_millis((moment * 1000.0) as i64));
        work.waiting = row.get::<_, Option<String>>(3)?.and_then(|text| serde_json::from_str(&text).ok());
        Ok(Some(work))
    }

    fn works(&self, rest: &str, values: impl rusqlite::Params) -> Result<Vec<LongWork>> {
        let connection = self.open_database()?;
        let mut statement = connection.prepare(&format!("SELECT payload, state, finished, waiting FROM long_work {rest}"))?;
        let rows = statement.query_map(values, Self::read)?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows.into_iter().flatten().collect())
    }

    pub fn work(&self, id: Uuid) -> Result<Option<LongWork>> {
        Ok(self.works("WHERE id = ?1", [id.to_string()])?.pop())
    }

    /// Newest first.
    pub fn recent(&self, limit: u32) -> Result<Vec<LongWork>> {
        self.works("ORDER BY created DESC LIMIT ?1", [limit])
    }

    /// What the runner has to do, oldest first.
    pub fn open(&self) -> Result<Vec<LongWork>> {
        self.works("WHERE state = 'running' ORDER BY created", [])
    }

    /// Changes the state only from one of `states`, so a late click cannot undo what happened meanwhile.
    pub fn advance(&self, id: Uuid, states: &[LongState], state: LongState) -> Result<bool> {
        let names = states.iter().map(|state| format!("'{}'", state.name())).collect::<Vec<_>>().join(", ");
        let over = matches!(state, LongState::Finished | LongState::Stopped).then(|| seconds(Utc::now()));
        self.transaction(|connection| {
            let changed = connection.execute(
                &format!("UPDATE long_work SET state = ?1, finished = ?2, waiting = NULL WHERE id = ?3 AND state IN ({names})"),
                params![state.name(), over, id.to_string()],
            )?;
            Ok(changed > 0)
        })
    }

    pub fn note(&self, id: Uuid, waiting: Option<&LongWait>) -> Result<()> {
        let text = waiting.map(serde_json::to_string).transpose()?;
        self.transaction(|connection| Ok(connection.execute("UPDATE long_work SET waiting = ?1 WHERE id = ?2", params![text, id.to_string()]).map(|_| ())?))
    }

    pub fn parts(&self, id: Uuid, status: Option<PartStatus>, from: usize, limit: usize) -> Result<Vec<LongPart>> {
        let connection = self.open_database()?;
        let only = status.map(|status| format!(" AND status = '{}'", status.name())).unwrap_or_default();
        let mut statement = connection.prepare(&format!("SELECT payload FROM long_parts WHERE work = ?1 AND number >= ?2{only} ORDER BY number LIMIT ?3"))?;
        let rows = statement.query_map(params![id.to_string(), from as i64, limit as i64], |row| row.get::<_, Vec<u8>>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        rows.iter().map(|payload| Ok(serde_json::from_slice(payload)?)).collect()
    }

    pub fn all_parts(&self, id: Uuid, status: Option<PartStatus>) -> Result<Vec<LongPart>> {
        self.parts(id, status, 1, MOST_PARTS)
    }

    pub fn save(&self, part: &LongPart, id: Uuid) -> Result<()> {
        self.transaction(|connection| write(connection, id, part))
    }

    pub fn progress(&self, id: Uuid, now: DateTime<Utc>) -> Result<LongProgress> {
        let connection = self.open_database()?;
        let mut progress = LongProgress::default();
        let mut statement = connection.prepare("SELECT status, COUNT(*) FROM long_parts WHERE work = ?1 GROUP BY status")?;
        for row in statement.query_map([id.to_string()], |row| Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)? as usize)))? {
            let (status, count) = row?;
            progress.total += count;
            match status.as_str() {
                "done" => progress.done = count,
                "running" => progress.running = count,
                "failed" => progress.failed = count,
                "skipped" => progress.skipped = count,
                _ => progress.waiting += count,
            }
        }
        let mut statement = connection.prepare("SELECT finished FROM long_parts WHERE work = ?1 AND status = 'done' AND finished IS NOT NULL ORDER BY finished DESC LIMIT 20")?;
        let latest = statement.query_map([id.to_string()], |row| row.get::<_, f64>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let left = progress.waiting + progress.running;
        // A pause or a night's sleep in between would make the estimate absurd.
        if let (true, Some(last), Some(first)) = (left > 0 && latest.len() > 2, latest.first(), latest.last()) {
            if last > first && seconds(now) - last < 3600.0 {
                progress.seconds_left = Some(((last - first) / (latest.len() - 1) as f64 * left as f64) as u64);
            }
        }
        Ok(progress)
    }

    /// Parts that were under way when the last runner ended go back in line. Only the
    /// one runner may call this, because nothing else can tell that they are not running.
    pub fn recover(&self, bridge: &Bridge) -> Result<()> {
        for work in self.works("WHERE id IN (SELECT work FROM long_parts WHERE status = 'running')", [])? {
            for mut part in self.all_parts(work.id, Some(PartStatus::Running))? {
                part.status = PartStatus::Waiting;
                part.interrupted = true;
                self.save(&part, work.id)?;
            }
        }
        let log = TeamJobLog::new(&self.root);
        let ids: BTreeSet<Uuid> = self.recent(200)?.iter().map(|work| work.id).collect();
        for mut job in log.running()?.into_iter().filter(|job| job.part.is_some_and(|part| ids.contains(&part.batch))) {
            job.status = "interrupted".to_string();
            job.finished = Some(Utc::now());
            job.result = Some("The app or the computer was closed while this part was under way. The part starts again by itself.".to_string());
            log.save(&job)?;
            bridge.note_what_it_left(job.id)?;
        }
        Ok(())
    }

    /// Gives the parts nobody could finish, and the skipped ones, to the team again.
    pub fn retry(&self, id: Uuid) -> Result<usize> {
        let mut again = self.all_parts(id, Some(PartStatus::Failed))?;
        again.extend(self.all_parts(id, Some(PartStatus::Skipped))?);
        for part in &mut again {
            part.status = PartStatus::Waiting;
            part.rounds = 0;
            part.retry_at = None;
            part.tried.clear();
            part.handovers.clear();
            self.save(part, id)?;
        }
        Ok(again.len())
    }
}

/// Long work as the user sees it.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LongWorkStatus {
    pub id: Uuid,
    pub title: String,
    pub state: LongState,
    pub label: String,
    pub summary: String,
    pub waiting: Option<String>,
    pub needs_user: bool,
    pub reason: Option<WaitReason>,
    pub workspace: Option<PathBuf>,
    pub progress: LongProgress,
    pub created: DateTime<Utc>,
}

impl LongWorkStatus {
    /// What is open, and what ended in the last day.
    pub fn current(engine: &Engine, arabic: bool) -> Result<Vec<Self>> {
        let store = LongWorkStore::new(&engine.root);
        let now = Utc::now();
        let recent = store.recent(20)?.into_iter().filter(|work| work.finished.is_none_or(|finished| now - finished < Duration::days(1)));
        recent.map(|work| Ok(Self::of(&work, store.progress(work.id, now)?, arabic))).collect()
    }

    pub fn of(work: &LongWork, progress: LongProgress, arabic: bool) -> Self {
        Self {
            id: work.id,
            title: work.title.clone(),
            state: work.state,
            label: label(work, &progress, arabic).to_string(),
            summary: summary(work, &progress, arabic),
            waiting: work.waiting.as_ref().filter(|_| work.state == LongState::Running).map(|wait| wait.text(arabic)),
            needs_user: work.state == LongState::Running && work.waiting.as_ref().is_some_and(LongWait::needs_user),
            reason: work.waiting.as_ref().map(|wait| wait.reason),
            workspace: work.workspace.clone(),
            progress,
            created: work.created,
        }
    }
}

fn label(work: &LongWork, progress: &LongProgress, arabic: bool) -> &'static str {
    let (ar, en) = match (work.state, &work.waiting) {
        (LongState::Running, None) => ("شغّال", "Running"),
        (LongState::Running, Some(wait)) if wait.needs_user() => ("محتاجك", "Needs you"),
        (LongState::Running, Some(_)) => ("مستني", "Waiting"),
        (LongState::Paused, _) => ("واقف مؤقتًا", "Paused"),
        (LongState::Stopped, _) => ("اتوقف", "Stopped"),
        (LongState::Finished, _) if progress.failed > 0 => ("خلص وناقصه حاجات", "Ended with gaps"),
        (LongState::Finished, _) => ("خلص", "Finished"),
    };
    if arabic { ar } else { en }
}

fn summary(work: &LongWork, progress: &LongProgress, arabic: bool) -> String {
    let people = |count: usize, one: &str, many: &str| match count {
        1 => format!("واحد {one}"),
        2 => format!("اتنين {many}"),
        _ => format!("{count} {many}"),
    };
    let mut parts = vec![if arabic { format!("خلص {} من {}", progress.done, progress.total) } else { format!("{} of {} done", progress.done, progress.total) }];
    if progress.running > 0 {
        parts.push(if arabic { format!("{} دلوقتي", people(progress.running, "شغّال", "شغالين")) } else { format!("{} under way", progress.running) });
    }
    if progress.failed > 0 {
        parts.push(if arabic { people(progress.failed, "ما نفعش", "ما نفعوش") } else { format!("{} did not work out", progress.failed) });
    }
    if progress.skipped > 0 {
        parts.push(if arabic { people(progress.skipped, "اتوقف", "اتوقفوا") } else { format!("{} stopped", progress.skipped) });
    }
    if let (LongState::Running, None, Some(left)) = (work.state, &work.waiting, progress.seconds_left.filter(|left| *left >= 60)) {
        let time = duration(left, arabic);
        parts.push(if arabic { format!("فاضل حوالي {time}") } else { format!("about {time} left") });
    }
    parts.join(" · ")
}

fn duration(seconds: u64, arabic: bool) -> String {
    // Arabic has a form for one, for two, for three to ten and for more.
    let counted = |count: u64, one: &str, two: &str, few: &str| match count {
        1 => one.to_string(),
        2 => two.to_string(),
        3..=10 => format!("{count} {few}"),
        _ => format!("{count} {one}"),
    };
    let rounded = |unit: u64| (seconds + unit / 2) / unit;
    let (minutes, hours, days) = (seconds / 60, rounded(3600), rounded(86_400));
    match arabic {
        true if minutes < 90 => counted(minutes, "دقيقة", "دقيقتين", "دقايق"),
        true if hours < 48 => counted(hours, "ساعة", "ساعتين", "ساعات"),
        true => counted(days, "يوم", "يومين", "أيام"),
        false if minutes < 90 => format!("{minutes} min"),
        false if hours < 48 => format!("{hours} hours"),
        false => format!("{days} days"),
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PartView {
    pub number: usize,
    pub title: String,
    pub status: PartStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub job_id: Option<Uuid>,
    pub result: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub changed_files: Option<Vec<String>>,
}

/// What the primary is told about long work.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LongWorkReport {
    pub work_id: Uuid,
    pub title: String,
    pub state: LongState,
    pub progress: LongProgress,
    /// Why nothing is being done right now.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub waiting_for: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub needs_user: Option<bool>,
    /// A page of finished parts, and the part to ask for next to see more.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parts: Option<Vec<PartView>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_from: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_step: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LongAction {
    Status,
    Pause,
    Resume,
    Stop,
    Retry,
}

impl LongAction {
    pub const NAMES: [&'static str; 5] = ["status", "pause", "resume", "stop", "retry"];

    pub fn from_name(name: &str) -> Option<Self> {
        serde_json::from_value(serde_json::Value::String(name.to_string())).ok()
    }

    fn name(self) -> &'static str {
        Self::NAMES[self as usize]
    }
}

#[derive(Default)]
pub struct LongRequest {
    pub title: Option<String>,
    pub instructions: Option<String>,
    pub tasks: Vec<BatchPart>,
    pub cwd: Option<String>,
    pub timeout: Option<u64>,
    pub in_order: bool,
    pub work_id: Option<Uuid>,
}

const PAGE: usize = 20;
const SHORTEST: usize = 2_000;
const ONLY_INTERACTIVE: &str = "Kimi's plan is for interactive use only, so long work needs another worker. Ask the user to add one in Sudo Interns, or split the work into smaller requests while they are here.";

fn gone() -> Error {
    Error::invalid("This long work is no longer saved.")
}

/// Long work as the primary asks for it: saved in one call, done without it, and looked
/// at whenever it comes back.
impl Bridge {
    fn works(&self) -> LongWorkStore {
        LongWorkStore::new(&self.engine.root)
    }

    fn check_primary(&self, state: &WorkshopState) -> Result<Agent> {
        match (&state.team, self.client) {
            (Some(team), Some(client)) if team.primary == client => {
                team.validate()?;
                Ok(client)
            }
            _ => Err(Error::invalid("Open this team from its configured primary agent.")),
        }
    }

    pub fn start_long_work(&self, request: LongRequest) -> Result<LongWorkReport> {
        let state = self.state()?;
        let client = self.check_primary(&state)?;
        let first = request.tasks.first().ok_or_else(|| Error::invalid("Pass at least one task."))?;
        let works = self.works();
        let existing = match request.work_id {
            None => None,
            Some(id) => {
                let work = works.work(id)?.ok_or_else(gone)?;
                if request.cwd.is_some() || request.instructions.is_some() || request.timeout.is_some() || request.in_order {
                    return Err(Error::invalid("With workId pass only tasks. The rest stays as it was saved."));
                }
                if work.state == LongState::Stopped {
                    return Err(Error::invalid("The user stopped this long work. Resume it first, if that is what they want."));
                }
                Some(work)
            }
        };
        let wanted = existing.as_ref().map_or(request.cwd.clone(), |work| work.workspace.as_ref().map(|path| path.to_string_lossy().to_string()));
        let workspace = wanted.map(|path| self.engine.approved_workspace(&path)).transpose()?;
        self.require_consultation(&state, workspace.is_some())?;
        let instructions = request.instructions.clone().unwrap_or_default();
        if instructions.len() > 32 * 1024 {
            return Err(Error::invalid("Keep the shared instructions under 32 KB."));
        }
        let is_new = existing.is_none();
        let work = match existing {
            Some(work) => work,
            None => LongWork {
                id: Uuid::new_v4(),
                title: short_title(request.title.as_deref(), &first.brief)?,
                primary: client,
                workspace: workspace.clone(),
                instructions,
                timeout: self.seconds(request.timeout, &state)?,
                in_order: request.in_order,
                created: Utc::now(),
                state: LongState::Running,
                finished: None,
                waiting: None,
            },
        };
        // One that is too long for a worker would only be found out hours later, by every worker in turn.
        if request.tasks.iter().any(|part| part.brief.len() + work.instructions.len() > 100 * 1024) {
            return Err(Error::invalid("Keep each task with the shared instructions under 100 KB. Put longer texts in project files."));
        }
        let before = if is_new { Vec::new() } else { works.all_parts(work.id, None)? };
        if before.len() + request.tasks.len() > MOST_PARTS {
            return Err(Error::invalid(format!("Long work has at most {MOST_PARTS} parts.")));
        }
        let mut all: Vec<BatchPart> = before.iter().map(|part| BatchPart { files: part.files.clone(), ..Default::default() }).collect();
        all.extend(request.tasks.iter().cloned());
        // One after the other, parts may build on the same file.
        let places = scopes(&all, workspace.as_deref(), work.in_order)?;
        let mut new = Vec::new();
        for (index, (part, files)) in request.tasks.iter().zip(places.into_iter().skip(before.len())).enumerate() {
            new.push(LongPart {
                number: before.len() + index + 1,
                title: short_title(part.title.as_deref(), &part.brief)?,
                brief: part.brief.clone(),
                kind: known_kind(part.kind.as_deref()).map(str::to_string),
                files: workspace.is_some().then_some(files),
                ..Default::default()
            });
        }
        // Something only the user can change is said now, while they are here.
        for kind in new.iter().map(|part| part.kind.clone()).collect::<BTreeSet<_>>() {
            let order = WorkOrder { kind: kind.clone(), workspace: workspace.clone(), ..Default::default() };
            if let crate::long_work_runner::Choice::Wait(wait) = self.choose_for_long_work(&order, &state, &BTreeSet::new())? {
                if wait.needs_user() {
                    let worker = self.select(&Selection { kind: kind.as_deref(), for_project: workspace.is_some(), ..Default::default() })?;
                    return Err(Error::invalid(if crate::long_work_runner::plan_allows_it(worker) { wait.text(false) } else { ONLY_INTERACTIVE.to_string() }));
                }
            }
        }
        if is_new {
            works.create(&work, &new)?;
        } else {
            works.append(&new, work.id)?;
        }
        let started = LongWorkHost::new(&self.engine).ensure_running();
        let mut report = self.report(work.id, None, true)?;
        report.next_step = Some(format!(
            "{} and goes on without this conversation, also after a limit, a restart or a lost connection. Do not wait for it or poll it. Tell the user it is running, that they may close this chat, and that Sudo Interns shows its progress. More parts can be added with workId. When the user comes back, call long_work with this workId.",
            if started { "The work is under way" } else { "The work is saved and starts as soon as the Sudo Interns app is open" }
        ));
        Ok(report)
    }

    pub fn long_work(&self, id: Option<Uuid>, action: LongAction, from: usize) -> Result<Vec<LongWorkReport>> {
        self.check_primary(&self.state()?)?;
        let host = LongWorkHost::new(&self.engine);
        let Some(id) = id else {
            if action != LongAction::Status {
                return Err(Error::invalid("Pass the workId this is about."));
            }
            host.keep_running();
            return self.works().recent(10)?.iter().map(|work| self.report(work.id, None, true)).collect();
        };
        self.works().work(id)?.ok_or_else(gone)?;
        self.change_long_work(id, action)?;
        let alive = host.keep_running();
        Ok(vec![self.report(id, Some(from.max(1)), alive)?])
    }

    /// What a button in the app and the primary's tool both do.
    pub fn change_long_work(&self, id: Uuid, action: LongAction) -> Result<()> {
        use LongState::*;
        let works = self.works();
        let moved = match action {
            LongAction::Status => true,
            LongAction::Pause => works.advance(id, &[Running], Paused)?,
            LongAction::Resume => works.advance(id, &[Paused, Stopped], Running)?,
            LongAction::Stop => works.advance(id, &[Running, Paused], Stopped)?,
            LongAction::Retry => works.retry(id)? > 0,
        };
        if !moved {
            let state = works.work(id)?.map_or("gone", |work| work.state.name());
            return Err(Error::invalid(format!("Nothing to {}: this long work is {state}.", action.name())));
        }
        if action == LongAction::Retry {
            works.advance(id, &[Finished, Stopped], Running)?;
        }
        if matches!(action, LongAction::Resume | LongAction::Retry) {
            LongWorkHost::new(&self.engine).ensure_running();
        }
        Ok(())
    }

    /// Records one review for every finished part that has none of its own.
    pub fn review_long_work(&self, id: Uuid, decision: ReviewDecision, summary: &str, verification: &str, score: Option<u8>) -> Result<usize> {
        self.works().work(id)?.ok_or_else(gone)?;
        let log = TeamJobLog::new(&self.engine.root);
        let mut reviewed = 0;
        for job in self.works().all_parts(id, Some(PartStatus::Done))?.iter().filter_map(|part| part.job) {
            if log.get(job)?.is_some_and(|job| job.latest_review().is_none()) {
                self.review(job, decision, summary, verification, score)?;
                reviewed += 1;
            }
        }
        Ok(reviewed)
    }

    /// Long work a new conversation should know about: what is open, and what ended lately.
    pub fn current_long_work(&self) -> Result<Vec<LongWorkReport>> {
        let now = Utc::now();
        let recent = self.works().recent(20)?;
        let current = recent.iter().filter(|work| work.finished.is_none_or(|finished| now - finished < Duration::days(3)));
        current.take(5).map(|work| self.report(work.id, None, true)).collect()
    }

    fn report(&self, id: Uuid, from: Option<usize>, alive: bool) -> Result<LongWorkReport> {
        let works = self.works();
        let work = works.work(id)?.ok_or_else(gone)?;
        let progress = works.progress(id, Utc::now())?;
        let mut report = LongWorkReport {
            work_id: id,
            title: work.title,
            state: work.state,
            progress,
            waiting_for: work.waiting.as_ref().map(|wait| wait.text(false)),
            needs_user: work.waiting.as_ref().is_some_and(LongWait::needs_user).then_some(true),
            parts: None,
            next_from: None,
            next_step: None,
        };
        let Some(from) = from else { return Ok(report) };
        let mut over = works.parts(id, Some(PartStatus::Done), from, PAGE + 1)?;
        over.extend(works.parts(id, Some(PartStatus::Failed), from, PAGE + 1)?);
        over.sort_by_key(|part| part.number);
        report.next_from = over.get(PAGE).map(|part| part.number);
        report.parts = Some(
            over.into_iter()
                .take(PAGE)
                .map(|part| {
                    let text = part.result.unwrap_or_default();
                    PartView {
                        number: part.number,
                        title: part.title,
                        status: part.status,
                        provider: part.worker.map(Agent::provider_id),
                        job_id: part.job,
                        result: if text.chars().count() > SHORTEST { text.chars().take(SHORTEST).chain("…".chars()).collect() } else { text },
                        changed_files: part.changed_files.filter(|files| !files.is_empty()),
                    }
                })
                .collect(),
        );
        report.next_step = Some(match work.state {
            LongState::Running if report.needs_user == Some(true) => "Tell the user what it waits for.".to_string(),
            LongState::Running if !alive => "Nothing is being done right now. It was interrupted and starts again within about a minute if this chat or the Sudo Interns app stays open. If it does not, tell the user to open the Sudo Interns app.".to_string(),
            LongState::Running => "It goes on by itself. Tell the user how far it is, and do not poll it.".to_string(),
            LongState::Paused | LongState::Stopped => format!("The user or you {} it. Resume it only if the user wants that.", work.state.name()),
            LongState::Finished => format!(
                "{}Inspect the finished parts yourself, a sample with the riskiest ones when there are many, then call review with workId, or with a jobId for a single part. Send corrections as new tasks with workId.",
                if progress.failed > 0 {
                    format!("{} parts were not finished; their result says why. Fix the cause and call long_work with retry, or tell the user. ", progress.failed)
                } else {
                    String::new()
                }
            ),
        });
        Ok(report)
    }
}

/// Starts the process that does long work, when there is some and nobody does it. The
/// primary's connection asks for it when it opens and when it saves work, and the open app
/// every few seconds, which also covers a crash and a restarted computer.
#[derive(Clone)]
pub struct LongWorkHost {
    engine: Engine,
}

/// A runner that cannot start must not be started again and again.
const PATIENCE: std::time::Duration = std::time::Duration::from_secs(60);

impl LongWorkHost {
    pub fn new(engine: &Engine) -> Self {
        Self { engine: engine.clone() }
    }

    fn last_start(&self) -> PathBuf {
        self.engine.root.join("long-work.started")
    }

    /// Whether the saved work has, or now gets, someone who does it.
    pub fn ensure_running(&self) -> bool {
        let engine = &self.engine;
        // Looking must not create a database in a folder that has none.
        if !engine.root.join("worklog.sqlite").exists() || LongWorkStore::new(&engine.root).open().map_or(true, |open| open.is_empty()) {
            return false;
        }
        match engine.lock_long_work() {
            Ok(Some(lock)) => drop(lock),
            _ => return true,
        }
        let last = std::fs::metadata(self.last_start()).and_then(|data| data.modified()).ok();
        if last.and_then(|last| last.elapsed().ok()).is_some_and(|passed| passed < PATIENCE) {
            return false;
        }
        let launcher = launcher_path(engine);
        if !launcher.is_file() {
            return false;
        }
        let _ = std::fs::write(self.last_start(), b"");
        start_detached(&launcher, &["work"], &engine.home).is_ok()
    }

    /// Asks once more when a runner that just broke down has to wait its turn, for callers
    /// that nobody calls again.
    pub fn keep_running(&self) -> bool {
        if self.ensure_running() {
            return true;
        }
        if LongWorkStore::new(&self.engine.root).open().is_ok_and(|open| !open.is_empty()) {
            let host = self.clone();
            std::thread::spawn(move || {
                std::thread::sleep(PATIENCE + std::time::Duration::from_secs(1));
                host.ensure_running();
            });
        }
        false
    }

    /// The runner ended as it should, so the next one may start at once.
    pub fn forget_start(&self) {
        let _ = std::fs::remove_file(self.last_start());
    }
}

/// In a session of its own, so that it outlives whoever started it, and with none of
/// their open files. The client's own variables, such as its keys, are none of its business.
fn start_detached(program: &std::path::Path, arguments: &[&str], home: &std::path::Path) -> std::io::Result<()> {
    let prepare = || {
        let mut command = Command::new(program);
        command.args(arguments).env_clear().envs(crate::process::base_environment(home)).current_dir(home);
        command.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
        // The keychain and the user's data folder are found through these.
        for name in ["DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "SUDO_INTERNS_DATA_DIR", "SUDO_INTERNS_HOME"] {
            if let Some(value) = std::env::var_os(name) {
                command.env(name, value);
            }
        }
        command
    };
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        unsafe extern "C" {
            safe fn setsid() -> i32;
        }
        let mut command = prepare();
        // Only async-signal-safe calls between fork and exec.
        unsafe {
            command.pre_exec(|| {
                setsid();
                #[cfg(target_os = "linux")]
                {
                    unsafe extern "C" {
                        fn syscall(number: i64, ...) -> i64;
                    }
                    const CLOSE_RANGE: i64 = 436;
                    const ON_EXEC: u32 = 4;
                    // An old kernel without it leaves the files open, which harms nothing.
                    syscall(CLOSE_RANGE, 3u32, u32::MAX, ON_EXEC);
                }
                Ok(())
            });
        }
        let mut child = command.spawn()?;
        std::thread::spawn(move || child.wait());
        Ok(())
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        use windows_sys::Win32::Foundation::{SetHandleInformation, HANDLE_FLAG_INHERIT};
        use windows_sys::Win32::System::Console::{GetStdHandle, STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE};
        // The client waits for its pipes to close, so the runner must not keep copies of them.
        for name in [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE] {
            unsafe { SetHandleInformation(GetStdHandle(name), HANDLE_FLAG_INHERIT, 0) };
        }
        const NO_WINDOW: u32 = 0x0800_0000;
        const NEW_GROUP: u32 = 0x0000_0200;
        const LEAVE_JOB: u32 = 0x0100_0000;
        // A client may close everything in its job with itself. Not every job lets go.
        prepare().creation_flags(NO_WINDOW | NEW_GROUP | LEAVE_JOB).spawn().or_else(|_| prepare().creation_flags(NO_WINDOW | NEW_GROUP).spawn()).map(|_| ())
    }
}
