//! What the team did in the past week, in numbers the work log can prove.

use crate::log::TeamJobLog;
use crate::model::{Agent, ReviewDecision, TeamJob};
use crate::Result;
use chrono::{DateTime, Duration, Utc};
use serde::Serialize;
use std::collections::BTreeMap;
use std::path::Path;

const DAYS: i64 = 7;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Share {
    pub worker: Agent,
    pub tasks: usize,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WeekReport {
    pub finished: usize,
    /// Nobody could finish these.
    pub unfinished: usize,
    /// Work that moved to another worker, so that it did not stop.
    pub taken_over: usize,
    /// The primary reviewed these and wanted something different.
    pub sent_back: usize,
    pub reviewed: usize,
    /// Who finished how many, the most first.
    pub shares: Vec<Share>,
}

impl WeekReport {
    pub fn new(jobs: &[TeamJob], now: DateTime<Utc>) -> Self {
        let since = now - Duration::days(DAYS);
        let mut report = Self::default();
        let mut counts: BTreeMap<Agent, usize> = BTreeMap::new();
        for job in jobs {
            if job.finished.is_none_or(|ended| ended <= since) || job.status == "cancelled" {
                continue;
            }
            if job.handed_to.is_some() {
                report.taken_over += 1;
                continue;
            }
            if job.has_failed() {
                report.unfinished += 1;
                continue;
            }
            report.finished += 1;
            *counts.entry(job.worker).or_default() += 1;
            if !job.reviews.is_empty() {
                report.reviewed += 1;
                if job.reviews.iter().any(|review| review.decision != ReviewDecision::Accepted) {
                    report.sent_back += 1;
                }
            }
        }
        report.shares = counts.into_iter().map(|(worker, tasks)| Share { worker, tasks }).collect();
        report.shares.sort_by(|left, right| right.tasks.cmp(&left.tasks).then(left.worker.raw().cmp(right.worker.raw())));
        report
    }

    /// Every task of the week, however many long work made. A task runs an hour at most.
    pub fn read(root: &Path, now: DateTime<Utc>) -> Result<Self> {
        Ok(Self::new(&TeamJobLog::new(root).since(now - Duration::days(DAYS) - Duration::hours(2))?, now))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::TeamReview;

    fn ended(worker: Agent, status: &str, days_ago: i64) -> TeamJob {
        let end = Utc::now() - Duration::days(days_ago);
        TeamJob { status: status.into(), started: end, finished: Some(end), ..TeamJob::new(Some(Agent::Claude), worker, "t") }
    }

    #[test]
    fn counts_only_what_the_log_can_prove() {
        let review = TeamReview { decision: ReviewDecision::ChangesRequested, primary: Agent::Claude, summary: "s".into(), verification: "v".into(), score: None, created: Utc::now() };
        let jobs = [
            ended(Agent::Kimi, "reviewed", 1),
            TeamJob { reviews: vec![review], ..ended(Agent::Zai, "changes_requested", 1) },
            ended(Agent::Zai, "completed", 2),
            TeamJob { handed_to: Some(Agent::Zai), ..ended(Agent::Kimi, "handed_over", 1) },
            TeamJob { failed: Some(true), ..ended(Agent::Kimi, "needs_handoff", 1) },
            ended(Agent::Kimi, "cancelled", 1),
            ended(Agent::Kimi, "completed", 8),
            TeamJob::new(None, Agent::Kimi, "still running"),
        ];
        let report = WeekReport::new(&jobs, Utc::now());
        assert_eq!((report.finished, report.unfinished, report.taken_over, report.reviewed, report.sent_back), (3, 1, 1, 1, 1));
        assert_eq!(report.shares, [Share { worker: Agent::Zai, tasks: 2 }, Share { worker: Agent::Kimi, tasks: 1 }]);
    }
}
