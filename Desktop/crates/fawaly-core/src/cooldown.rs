//! A rest an assistant takes after it could not finish a task, so the work goes to the
//! others at once. It ends by itself, or earlier when a request succeeds.

use crate::engine::Engine;
use crate::model::Agent;
use crate::plan_limits::PlanLimits;
use crate::{paths, Error, Result};
use chrono::{DateTime, Duration, Local, NaiveTime, TimeZone, Utc};
use regex_lite::Regex;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

/// Whether a service's failure means the plan is used up, not that something broke.
pub fn names_plan_limit(message: &str) -> bool {
    let message = message.to_lowercase();
    ["usage limit", "hour limit", "weekly limit", "hit your limit", "limit will reset", "quota will reset", "quota exceeded", "exceeded your current quota", "quota reached", "quota limit"]
        .iter()
        .any(|words| message.contains(words))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    /// The subscription has no use left for now.
    Plan,
    /// Too many requests in a short time.
    Rate,
    /// The task failed or ran out of time.
    Failure,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Cooldown {
    pub reason: Reason,
    pub since: DateTime<Utc>,
    pub until: DateTime<Utc>,
    /// The end is the one in the provider's own numbers, so nothing is tried before it.
    #[serde(default)]
    pub stated: bool,
    /// When the provider was last asked about it, answered or not.
    #[serde(default)]
    pub asked: Option<DateTime<Utc>>,
}

impl Cooldown {
    pub fn new(reason: Reason, since: DateTime<Utc>, until: Option<DateTime<Utc>>) -> Self {
        // Where the service gives no time. A plan is tried again this often until it answers.
        let usual = Duration::minutes(if reason == Reason::Plan { 30 } else { 5 });
        // A misread time must not keep an assistant away for days.
        let until = until.map_or(since + usual, |until| until.clamp(since + Duration::minutes(1), since + Duration::hours(6)));
        Self { reason, since, until, stated: false, asked: None }
    }

    /// A plan that the provider itself shows as used up. None while it has use left.
    pub fn of_limits(limits: &PlanLimits, since: Option<DateTime<Utc>>, now: DateTime<Utc>) -> Option<Self> {
        let window = limits.used_up(now)?;
        let mut rest = Self::new(Reason::Plan, now, None);
        if let Some(resets) = window.resets {
            // A provider's own numbers may say a whole week.
            rest.until = resets.min(now + Duration::days(8));
        }
        rest.since = since.unwrap_or(now);
        rest.stated = true;
        rest.asked = Some(now);
        Some(rest)
    }

    pub fn after(message: &str, subscription: bool, now: DateTime<Utc>) -> Self {
        let lower = message.to_lowercase();
        let busy = ["429", "rate limit", "rate_limit", "too many requests", "overloaded", "resource_exhausted"];
        if subscription && names_plan_limit(message) {
            Self::new(Reason::Plan, now, renewal(message, now, &Local))
        } else if busy.iter().any(|words| lower.contains(words)) {
            Self::new(Reason::Rate, now, renewal(message, now, &Local))
        } else {
            Self::new(Reason::Failure, now, None)
        }
    }

    /// Whether the provider should be asked before this plan gets work again: every ten
    /// minutes, because a plan can be raised, and once when the rest is over.
    fn is_unsettled(&self, now: DateTime<Utc>) -> bool {
        self.reason == Reason::Plan && self.asked.is_none_or(|asked| now - asked >= Duration::minutes(10) || (self.until <= now && asked < self.until))
    }

    /// A service that refused for now gets no work. One that failed still does, after the others.
    pub fn refused(&self) -> bool {
        self.reason != Reason::Failure
    }
}

/// When the service said it will answer again, if it said so in a form that is known.
fn renewal<Z: TimeZone>(message: &str, now: DateTime<Utc>, zone: &Z) -> Option<DateTime<Utc>> {
    let parts = |pattern: &str| -> Option<Vec<String>> {
        let found = Regex::new(pattern).ok()?.captures(message)?;
        Some((1..found.len()).map(|index| found.get(index).map(|part| part.as_str().to_lowercase()).unwrap_or_default()).collect())
    };
    if let Some(stamp) = parts(r"(?i)limit reached\|(\d{10})") {
        return DateTime::from_timestamp(stamp[0].parse().ok()?, 0);
    }
    if let Some(wait) = parts(r"(?i)(?:again|resets?|retry|available)\s+(?:in|after)\s+(\d{1,6})\s*(h|m|s)[a-z]*(?:[\s,]+(?:and\s+)?(\d{1,4})\s*m)?") {
        let unit = match wait[1].as_str() {
            "h" => 3600,
            "m" => 60,
            _ => 1,
        };
        return Some(now + Duration::seconds(wait[0].parse::<i64>().ok()? * unit + wait[2].parse::<i64>().unwrap_or(0) * 60));
    }
    let clock = parts(r"(?i)resets?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)")?;
    let hour: u32 = clock[0].parse().ok().filter(|hour| (1..=12).contains(hour))?;
    let time = NaiveTime::from_hms_opt(hour % 12 + if clock[2] == "pm" { 12 } else { 0 }, clock[1].parse().unwrap_or(0), 0)?;
    let today = now.with_timezone(zone).date_naive();
    (0..3).filter_map(|day| zone.from_local_datetime(&(today + Duration::days(day)).and_time(time)).earliest()).map(|moment| moment.with_timezone(&Utc)).find(|moment| *moment > now)
}

impl Engine {
    fn cooldown_file(&self, agent: Agent) -> PathBuf {
        self.root.join("cooldowns").join(format!("{}.json", agent.raw()))
    }

    /// The last one, over or not, until a request succeeds.
    pub fn last_cooldown(&self, agent: Agent) -> Option<Cooldown> {
        serde_json::from_slice(&std::fs::read(self.cooldown_file(agent)).ok()?).ok()
    }

    /// Set while work should go to another assistant.
    pub fn cooldown(&self, agent: Agent) -> Option<Cooldown> {
        let now = Utc::now();
        self.last_cooldown(agent).filter(|rest| rest.until > now && rest.since <= now + Duration::seconds(1))
    }

    pub fn is_resting(&self, agent: Agent) -> bool {
        self.cooldown(agent).is_some_and(|rest| rest.refused())
    }

    /// Remembers whether the assistant could answer a request.
    pub fn note_answer<T>(&self, agent: Agent, answer: &Result<T>) {
        match answer {
            Ok(_) => self.forget_cooldown(agent),
            // Neither the user's own stop nor a task that never started says anything about the assistant.
            Err(Error::Stopped | Error::Cancelled | Error::Busy(_)) => {}
            Err(error) => self.save_cooldown(agent, &Cooldown::after(&error.to_string(), self.billing(agent) == "subscription", Utc::now())),
        }
    }

    pub fn forget_cooldown(&self, agent: Agent) {
        let _ = std::fs::remove_file(self.cooldown_file(agent));
    }

    /// Without this record the assistant is only tried once more than needed.
    fn save_cooldown(&self, agent: Agent, rest: &Cooldown) {
        if let Ok(data) = serde_json::to_vec(rest) {
            let _ = paths::write_atomic(&self.cooldown_file(agent), &data);
        }
    }

    /// The provider's own numbers decide over a guess. A plan they show as used up rests
    /// until it starts over, even before a task has failed at it. They end only a rest that
    /// came from them, because a service may refuse for a limit that they do not count.
    pub fn note_limits(&self, agent: Agent, limits: &PlanLimits, now: DateTime<Utc>) {
        let last = self.last_cooldown(agent).filter(|rest| rest.reason == Reason::Plan);
        if let Some(rest) = Cooldown::of_limits(limits, last.as_ref().map(|rest| rest.since), now) {
            return self.save_cooldown(agent, &rest);
        }
        match last {
            Some(rest) if rest.stated => self.forget_cooldown(agent),
            Some(rest) => self.save_cooldown(agent, &Cooldown { asked: Some(now), ..rest }),
            None => {}
        }
    }

    /// Asks about the plans that refused work, where the provider can be asked. A used-up
    /// plan takes minutes to say so in a task, and this takes a moment.
    pub fn settle_rests(&self, read: &dyn Fn(Agent) -> Option<PlanLimits>) {
        for agent in PlanLimits::READABLE {
            let now = Utc::now();
            let Some(rest) = self.last_cooldown(agent).filter(|rest| rest.is_unsettled(now)) else { continue };
            let limits = read(agent);
            // A task may have ended meanwhile, and it knows better.
            if self.last_cooldown(agent).as_ref() != Some(&rest) {
                continue;
            }
            match limits {
                Some(limits) => self.note_limits(agent, &limits, now),
                None => self.save_cooldown(agent, &Cooldown { asked: Some(now), ..rest }),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::plan_limits::Window;
    use crate::secrets::MemorySecrets;
    use std::sync::Arc;

    fn now() -> DateTime<Utc> {
        "2026-12-27T10:00:00Z".parse().unwrap()
    }

    #[test]
    fn a_refusal_rests_until_the_time_it_names() {
        let until = |message: &str| renewal(message, now(), &Utc).map(|time| time.format("%d %H:%M").to_string());
        assert_eq!(until("You've hit your limit, resets 3pm").as_deref(), Some("27 15:00"));
        assert_eq!(until("resets at 9:30 am").as_deref(), Some("28 09:30"));
        assert_eq!(until("Try again in 2 hours 15 minutes").as_deref(), Some("27 12:15"));
        assert_eq!(until("Claude AI usage limit reached|1798372800").as_deref(), Some("27 12:00"));
        assert_eq!(until("something broke"), None);
    }

    #[test]
    fn a_plan_a_rate_and_a_failure_are_told_apart() {
        assert_eq!(Cooldown::after("5-hour limit reached", true, now()).reason, Reason::Plan);
        assert_eq!(Cooldown::after("quota exceeded", false, now()).reason, Reason::Failure);
        assert_eq!(Cooldown::after("HTTP 429", false, now()).reason, Reason::Rate);
        let failure = Cooldown::after("it broke", true, now());
        assert!(!failure.refused());
        assert_eq!(failure.until - failure.since, Duration::minutes(5));
        assert_eq!(Cooldown::after("usage limit, try again in 90 hours", true, now()).until, now() + Duration::hours(6));
    }

    #[test]
    fn the_providers_numbers_decide_over_a_guess() {
        let folder = tempfile::tempdir().unwrap();
        let engine = Engine::with(folder.path().join("data"), folder.path().to_path_buf(), Arc::new(MemorySecrets::default()));
        let now = Utc::now();
        let limits = |used| PlanLimits { windows: vec![Window { minutes: Some(300), used, resets: Some(now + Duration::hours(3)) }], read: now };
        engine.note_limits(Agent::Codex, &limits(100), now);
        let rest = engine.cooldown(Agent::Codex).unwrap();
        assert!(rest.stated && rest.refused() && (rest.until - now - Duration::hours(3)).num_seconds().abs() < 2);
        engine.note_limits(Agent::Codex, &limits(40), now);
        assert_eq!(engine.last_cooldown(Agent::Codex), None);
        // A refusal for a limit they do not count stays.
        engine.note_answer::<()>(Agent::Minimax, &Err(Error::invalid("HTTP 429")));
        engine.note_limits(Agent::Minimax, &limits(10), now);
        assert!(engine.is_resting(Agent::Minimax));
        engine.note_answer(Agent::Minimax, &Ok(()));
        assert!(!engine.is_resting(Agent::Minimax));
        engine.note_answer::<()>(Agent::Minimax, &Err(Error::busy("in use")));
        assert_eq!(engine.last_cooldown(Agent::Minimax), None);
    }
}
