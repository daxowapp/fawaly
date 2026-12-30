use crate::model::*;
use crate::store::ApiAssistant;
use crate::{Error, Result};
use chrono::{DateTime, Duration, Utc};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use std::path::{Path, PathBuf};
use std::time::Duration as StdDuration;
use uuid::Uuid;

pub(crate) fn open(root: &Path) -> Result<Connection> {
    crate::paths::ensure_private_dir(root)?;
    let connection = Connection::open(root.join("worklog.sqlite"))?;
    // Dozens of workers may write at once. A finished answer must not be lost to a short wait.
    connection.busy_timeout(StdDuration::from_secs(30))?;
    connection.execute_batch(
        "CREATE TABLE IF NOT EXISTS team_jobs(id TEXT PRIMARY KEY, started REAL NOT NULL, payload BLOB NOT NULL);
         CREATE TABLE IF NOT EXISTS consults(id TEXT PRIMARY KEY, created REAL NOT NULL, status TEXT NOT NULL, record TEXT NOT NULL);
         CREATE TABLE IF NOT EXISTS api_usage(agent TEXT, day TEXT, requests INTEGER NOT NULL DEFAULT 0, input INTEGER NOT NULL DEFAULT 0, output INTEGER NOT NULL DEFAULT 0, reports INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(agent,day));",
    )?;
    Ok(connection)
}

#[derive(Clone)]
pub struct TeamJobLog {
    root: PathBuf,
}

/// So many in a row are no longer chance.
pub const FAILURES_IN_A_ROW: usize = 3;

impl TeamJobLog {
    pub fn new(root: &Path) -> Self {
        Self { root: root.to_path_buf() }
    }

    pub fn save(&self, job: &TeamJob) -> Result<()> {
        open(&self.root)?.execute(
            "INSERT INTO team_jobs(id, started, payload) VALUES (?1, ?2, ?3) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload",
            params![job.id.to_string(), job.started.timestamp_millis() as f64 / 1000.0, serde_json::to_vec(job)?],
        )?;
        Ok(())
    }

    pub fn recent(&self, limit: u32) -> Result<Vec<TeamJob>> {
        let connection = open(&self.root)?;
        let mut statement = connection.prepare("SELECT payload FROM team_jobs ORDER BY started DESC LIMIT ?1")?;
        let rows = statement.query_map([limit.max(1)], |row| row.get::<_, Vec<u8>>(0))?;
        // One record that cannot be read must not hide the rest of the history.
        Ok(rows.collect::<std::result::Result<Vec<_>, _>>()?.iter().filter_map(|payload| serde_json::from_slice(payload).ok()).collect())
    }

    /// The unfinished jobs, however long the history is.
    pub fn running(&self) -> Result<Vec<TeamJob>> {
        self.matching("instr(CAST(payload AS TEXT), '\"status\":\"running\"') > 0").map(|jobs| jobs.into_iter().filter(|job| job.status == "running").collect())
    }

    /// Every job started after a moment, newest first.
    pub fn since(&self, moment: DateTime<Utc>) -> Result<Vec<TeamJob>> {
        self.matching(&format!("started > {}", moment.timestamp()))
    }

    /// `filter` is always written by this file, never by a user.
    fn matching(&self, filter: &str) -> Result<Vec<TeamJob>> {
        let connection = open(&self.root)?;
        let mut statement = connection.prepare(&format!("SELECT payload FROM team_jobs WHERE {filter} ORDER BY started DESC"))?;
        let rows = statement.query_map([], |row| row.get::<_, Vec<u8>>(0))?;
        Ok(rows.collect::<std::result::Result<Vec<_>, _>>()?.iter().filter_map(|payload| serde_json::from_slice(payload).ok()).collect())
    }

    /// Whether an assistant's latest tasks all failed today, with no answer from it since.
    /// The jobs come newest first.
    pub fn keeps_failing(agent: Agent, jobs: &[TeamJob], answered: Option<DateTime<Utc>>, now: DateTime<Utc>) -> bool {
        let latest: Vec<&TeamJob> = jobs.iter().filter(|job| job.worker == agent && job.status != "running").take(FAILURES_IN_A_ROW).collect();
        let Some(last) = latest.first().map(|job| job.started) else { return false };
        latest.len() == FAILURES_IN_A_ROW
            && last > now - Duration::days(1)
            && latest.iter().all(|job| job.failed.unwrap_or(job.status == "failed"))
            && answered.is_none_or(|answered| answered < last)
    }

    pub fn get(&self, id: Uuid) -> Result<Option<TeamJob>> {
        let connection = open(&self.root)?;
        let payload: Option<Vec<u8>> = connection
            .query_row("SELECT payload FROM team_jobs WHERE id = ?1", [id.to_string()], |row| row.get(0))
            .optional()?;
        payload.map(|data| Ok(serde_json::from_slice(&data)?)).transpose()
    }

    /// Closes a job whose engine died. Only a job still marked running changes.
    pub fn mark_interrupted(&self, id: Uuid) -> Result<bool> {
        let mut connection = open(&self.root)?;
        let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let payload: Option<Vec<u8>> = transaction
            .query_row("SELECT payload FROM team_jobs WHERE id = ?1", [id.to_string()], |row| row.get(0))
            .optional()?;
        let Some(payload) = payload else { return Ok(false) };
        let mut job: TeamJob = serde_json::from_slice(&payload)?;
        if job.status != "running" {
            return Ok(false);
        }
        job.status = "interrupted".to_string();
        job.finished = Some(Utc::now());
        job.result = Some("The engine stopped before this job finished. Review the workspace for partial edits.".to_string());
        job.review_required = true;
        transaction.execute("UPDATE team_jobs SET payload = ?1 WHERE id = ?2", params![serde_json::to_vec(&job)?, id.to_string()])?;
        transaction.commit()?;
        Ok(true)
    }

    pub fn record_review(&self, id: Uuid, review: TeamReview) -> Result<TeamJob> {
        if review.summary.trim().is_empty()
            || review.summary.len() > 2_048
            || review.verification.trim().is_empty()
            || review.verification.len() > 12_288
            || review.score.is_some_and(|score| !(1..=5).contains(&score))
        {
            return Err(Error::invalid("Record a review summary, verification evidence, and an optional score from 1 to 5."));
        }
        let mut connection = open(&self.root)?;
        let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let payload: Option<Vec<u8>> = transaction
            .query_row("SELECT payload FROM team_jobs WHERE id = ?1", [id.to_string()], |row| row.get(0))
            .optional()?;
        let payload = payload.ok_or_else(|| Error::invalid("This worker result is no longer available."))?;
        let mut job: TeamJob = serde_json::from_slice(&payload)?;
        if job.primary != Some(review.primary) || job.finished.is_none() || job.status == "running" {
            return Err(Error::invalid("Only the job's primary can review a finished worker result."));
        }
        let same = job.reviews.last().is_some_and(|last| {
            last.decision == review.decision && last.summary == review.summary && last.verification == review.verification && last.score == review.score
        });
        job.status = match review.decision {
            ReviewDecision::Accepted => "reviewed",
            ReviewDecision::ChangesRequested => "changes_requested",
            ReviewDecision::Rejected => "rejected",
        }
        .to_string();
        job.review_required = review.decision == ReviewDecision::ChangesRequested;
        if !same {
            job.reviews.push(review);
        }
        transaction.execute("UPDATE team_jobs SET payload = ?1 WHERE id = ?2", params![serde_json::to_vec(&job)?, id.to_string()])?;
        transaction.commit()?;
        Ok(job)
    }
}

/// Long work saves a record for each part, so the work log would grow for ever. What is
/// recent stays, and so do the newest records however old they are.
pub struct WorkHistory {
    pub root: PathBuf,
    pub most_jobs: u32,
    pub most_consults: u32,
}

impl WorkHistory {
    pub const DAYS: i64 = 90;

    pub fn new(root: &Path) -> Self {
        Self { root: root.to_path_buf(), most_jobs: 5_000, most_consults: 1_000 }
    }

    /// The number of records removed.
    pub fn trim(&self, now: DateTime<Utc>) -> Result<usize> {
        let before = (now - Duration::days(Self::DAYS)).timestamp() as f64;
        let mut connection = open(&self.root)?;
        let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let jobs = transaction.execute(
            "DELETE FROM team_jobs WHERE started < ?1 AND id NOT IN (SELECT id FROM team_jobs ORDER BY started DESC LIMIT ?2)",
            params![before, self.most_jobs],
        )?;
        let consults = transaction.execute(
            "DELETE FROM consults WHERE created < ?1 AND status != 'open' AND id NOT IN (SELECT id FROM consults ORDER BY created DESC LIMIT ?2)",
            params![before, self.most_consults],
        )?;
        transaction.commit()?;
        Ok(jobs + consults)
    }
}

#[derive(Clone)]
pub struct ConsultLog {
    root: PathBuf,
}

impl ConsultLog {
    /// When an assistant last answered as an advisor.
    pub fn last_answer(agent: Agent, records: &[ConsultRecord]) -> Option<DateTime<Utc>> {
        records.iter().filter(|record| Agent::from_provider(&record.provider) == Some(agent)).flat_map(|record| &record.rounds).filter(|round| round.status == "completed").map(|round| round.finished_at).max()
    }

    pub fn new(root: &Path) -> Self {
        Self { root: root.to_path_buf() }
    }

    fn status_name(status: ConsultStatus) -> &'static str {
        match status {
            ConsultStatus::Open => "open",
            ConsultStatus::Closed => "closed",
            ConsultStatus::NoDecision => "no_decision",
        }
    }

    pub fn insert(&self, record: &ConsultRecord) -> Result<()> {
        open(&self.root)?.execute(
            "INSERT INTO consults(id, created, status, record) VALUES(?1, ?2, ?3, ?4)",
            params![record.id.to_string(), record.created.timestamp_millis() as f64 / 1000.0, Self::status_name(record.status), serde_json::to_string(record)?],
        )?;
        Ok(())
    }

    /// Compare-and-swap, so two engines cannot both extend the same round.
    pub fn update(&self, record: &ConsultRecord, previous: &ConsultRecord) -> Result<()> {
        let changed = open(&self.root)?.execute(
            "UPDATE consults SET status = ?1, record = ?2 WHERE id = ?3 AND record = ?4",
            params![Self::status_name(record.status), serde_json::to_string(record)?, record.id.to_string(), serde_json::to_string(previous)?],
        )?;
        if changed == 1 {
            Ok(())
        } else {
            Err(Error::invalid("Consultation not saved."))
        }
    }

    pub fn get(&self, id: Uuid) -> Result<Option<ConsultRecord>> {
        let connection = open(&self.root)?;
        let record: Option<String> = connection
            .query_row("SELECT record FROM consults WHERE id = ?1", [id.to_string()], |row| row.get(0))
            .optional()?;
        record.map(|text| Ok(serde_json::from_str(&text)?)).transpose()
    }

    pub fn recent(&self, limit: u32) -> Result<Vec<ConsultRecord>> {
        let connection = open(&self.root)?;
        let mut statement = connection.prepare("SELECT record FROM consults ORDER BY created DESC, id DESC LIMIT ?1")?;
        let rows = statement.query_map([limit.clamp(1, 1000)], |row| row.get::<_, String>(0))?;
        Ok(rows.collect::<std::result::Result<Vec<_>, _>>()?.iter().filter_map(|record| serde_json::from_str(record).ok()).collect())
    }

    /// Open consultations older than 24 hours become "no decision recorded".
    pub fn expire_open(&self) -> Result<()> {
        let connection = open(&self.root)?;
        let records: Vec<String> = {
            let mut statement = connection.prepare("SELECT record FROM consults WHERE status = 'open'")?;
            let rows = statement.query_map([], |row| row.get::<_, String>(0))?;
            rows.collect::<std::result::Result<_, _>>()?
        };
        let now = Utc::now();
        for text in records {
            let Ok(mut record) = serde_json::from_str::<ConsultRecord>(&text) else { continue };
            if now - record.created > Duration::hours(24) {
                record.status = ConsultStatus::NoDecision;
                record.updated = now;
                connection.execute(
                    "UPDATE consults SET status = 'no_decision', record = ?1 WHERE id = ?2",
                    params![serde_json::to_string(&record)?, record.id.to_string()],
                )?;
            }
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Serialize)]
pub struct UsageTotals {
    pub requests: i64,
    pub input: i64,
    pub output: i64,
    pub reports: i64,
}

#[derive(Clone)]
pub struct ApiUsage {
    root: PathBuf,
}

impl ApiUsage {
    pub fn new(root: &Path) -> Self {
        Self { root: root.to_path_buf() }
    }

    fn day() -> String {
        Utc::now().format("%Y-%m-%d").to_string()
    }

    pub fn totals(&self, agent: Agent) -> Result<UsageTotals> {
        Self::totals_on(&open(&self.root)?, agent)
    }

    fn totals_on(connection: &Connection, agent: Agent) -> Result<UsageTotals> {
        Ok(connection
            .query_row(
                "SELECT requests,input,output,reports FROM api_usage WHERE agent=?1 AND day=?2",
                params![agent.raw(), Self::day()],
                |row| Ok(UsageTotals { requests: row.get(0)?, input: row.get(1)?, output: row.get(2)?, reports: row.get(3)? }),
            )
            .optional()?
            .unwrap_or_default())
    }

    /// Reserves a request before it is sent, so concurrent engines share one cap.
    pub fn reserve(&self, assistant: &ApiAssistant) -> Result<()> {
        let mut connection = open(&self.root)?;
        let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if Self::totals_on(&transaction, assistant.agent)?.requests >= i64::from(assistant.daily_request_limit) {
            return Err(Error::invalid("This assistant reached your local daily API-request cap. Change the cap in Sudo Interns or wait until the next UTC day. No fallback was sent."));
        }
        transaction.execute(
            "INSERT INTO api_usage(agent,day,requests) VALUES (?1,?2,1) ON CONFLICT(agent,day) DO UPDATE SET requests=requests+1",
            params![assistant.agent.raw(), Self::day()],
        )?;
        transaction.commit()?;
        Ok(())
    }

    pub fn record(&self, agent: Agent, input: i64, output: i64) -> Result<()> {
        if !(0..=1_000_000_000).contains(&input) || !(0..=1_000_000_000).contains(&output) {
            return Ok(());
        }
        open(&self.root)?.execute(
            "UPDATE api_usage SET input=input+?1, output=output+?2, reports=reports+1 WHERE agent=?3 AND day=?4",
            params![input, output, agent.raw(), Self::day()],
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::ApiAssistant;

    fn job() -> TeamJob {
        TeamJob {
            status: "needs_handoff".into(),
            finished: Some(Utc::now()),
            result: Some("done".into()),
            review_required: true,
            ..TeamJob::new(Some(Agent::Codex), Agent::Kimi, "t")
        }
    }

    fn review(primary: Agent, decision: ReviewDecision) -> TeamReview {
        TeamReview { decision, primary, summary: "s".into(), verification: "v".into(), score: Some(4), created: Utc::now() }
    }

    #[test]
    fn review_requires_the_jobs_primary_and_updates_status() {
        let root = tempfile::tempdir().unwrap();
        let log = TeamJobLog::new(root.path());
        let job = job();
        log.save(&job).unwrap();
        assert!(log.record_review(job.id, review(Agent::Claude, ReviewDecision::Accepted)).is_err());
        let updated = log.record_review(job.id, review(Agent::Codex, ReviewDecision::Accepted)).unwrap();
        assert_eq!(updated.status, "reviewed");
        assert!(!updated.review_required);
        assert_eq!(updated.reviews.len(), 1);
    }

    #[test]
    fn running_jobs_cannot_be_reviewed() {
        let root = tempfile::tempdir().unwrap();
        let log = TeamJobLog::new(root.path());
        let mut running = job();
        running.status = "running".into();
        running.finished = None;
        log.save(&running).unwrap();
        assert!(log.record_review(running.id, review(Agent::Codex, ReviewDecision::Accepted)).is_err());
    }

    #[test]
    fn only_a_running_job_can_be_marked_interrupted() {
        let root = tempfile::tempdir().unwrap();
        let log = TeamJobLog::new(root.path());
        let finished = job();
        log.save(&finished).unwrap();
        assert!(!log.mark_interrupted(finished.id).unwrap());
        assert_eq!(log.get(finished.id).unwrap().unwrap().status, "needs_handoff");
        let mut running = job();
        running.status = "running".into();
        running.finished = None;
        log.save(&running).unwrap();
        assert!(log.mark_interrupted(running.id).unwrap());
        let closed = log.get(running.id).unwrap().unwrap();
        assert_eq!(closed.status, "interrupted");
        assert!(closed.finished.is_some(), "it can now be reviewed");
    }

    #[test]
    fn usage_cap_is_enforced_before_sending() {
        let root = tempfile::tempdir().unwrap();
        let usage = ApiUsage::new(root.path());
        let mut assistant = ApiAssistant::preset(Agent::Deepseek);
        assistant.daily_request_limit = 1;
        usage.reserve(&assistant).unwrap();
        assert!(usage.reserve(&assistant).is_err());
        assert_eq!(usage.totals(Agent::Deepseek).unwrap().requests, 1);
    }

    #[test]
    fn old_records_go_but_the_newest_stay() {
        let root = tempfile::tempdir().unwrap();
        let log = TeamJobLog::new(root.path());
        for age in [1, 100, 120, 200] {
            log.save(&TeamJob { started: Utc::now() - Duration::days(age), ..job() }).unwrap();
        }
        let history = WorkHistory { most_jobs: 2, ..WorkHistory::new(root.path()) };
        assert_eq!(history.trim(Utc::now()).unwrap(), 2);
        assert_eq!(log.recent(10).unwrap().len(), 2);
        assert_eq!(history.trim(Utc::now()).unwrap(), 0);
    }

    #[test]
    fn running_jobs_are_found_behind_a_long_history() {
        let root = tempfile::tempdir().unwrap();
        let log = TeamJobLog::new(root.path());
        let old = TeamJob { started: Utc::now() - Duration::hours(5), ..TeamJob::new(None, Agent::Kimi, "says \"status\":\"running\"") };
        log.save(&old).unwrap();
        for _ in 0..5 {
            log.save(&job()).unwrap();
        }
        assert_eq!(log.running().unwrap().iter().map(|job| job.id).collect::<Vec<_>>(), [old.id]);
        assert_eq!(log.since(Utc::now() - Duration::hours(1)).unwrap().len(), 5);
    }
}
