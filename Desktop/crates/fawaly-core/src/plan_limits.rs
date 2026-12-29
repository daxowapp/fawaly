//! How much of a subscription is used, in the provider's own numbers. Only a provider with
//! an official way to ask is asked. For the others nothing is shown rather than a guess.

use crate::engine::Engine;
use crate::http::HttpRequest;
use crate::model::Agent;
use crate::process;
use crate::signin::NativeSignIn;
use crate::store::ApiAssistantStore;
use chrono::{DateTime, Duration, Utc};
use serde::Serialize;
use serde_json::Value;
use std::sync::atomic::AtomicBool;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Window {
    /// How long it runs, as five hours or a week. None where the provider does not say.
    pub minutes: Option<i64>,
    /// 0 to 100.
    pub used: u8,
    pub resets: Option<DateTime<Utc>>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct PlanLimits {
    pub windows: Vec<Window>,
    pub read: DateTime<Utc>,
}

/// The three messages Codex's documented app server needs. Nothing is sent to a model.
const CODEX_REQUEST: &str = concat!(
    r#"{"method":"initialize","id":0,"params":{"clientInfo":{"name":"sudo_interns","title":"Sudo Interns","version":"1.0"}}}"#,
    "\n",
    r#"{"method":"initialized"}"#,
    "\n",
    r#"{"method":"account/rateLimits/read","id":1}"#,
    "\n"
);
const MINIMAX_ADDRESS: &str = "https://api.minimax.io/backend/account/token_plan/remains_percent";

/// Any use at all shows as used, and only a plan with nothing left shows as used up.
fn percent(value: f64) -> u8 {
    let most = if value < 100.0 { 99.0 } else { 100.0 };
    if value.is_finite() { value.ceil().clamp(0.0, most) as u8 } else { 0 }
}

impl PlanLimits {
    /// Codex answers through its own program, and MiniMax through a documented address for
    /// plan keys. The sign-in itself is never read.
    pub const READABLE: [Agent; 2] = [Agent::Codex, Agent::Minimax];

    /// The limits still running. One that has started over since it was read says nothing now.
    pub fn current(&self, now: DateTime<Utc>) -> Vec<&Window> {
        self.windows.iter().filter(|window| window.resets.map_or(now - self.read < Duration::hours(1), |resets| resets > now)).collect()
    }

    /// The one that holds the work back, and the last to start over where there are several.
    pub fn used_up(&self, now: DateTime<Utc>) -> Option<&Window> {
        self.current(now).into_iter().filter(|window| window.used >= 100).max_by_key(|window| window.resets)
    }

    fn of(windows: Vec<Window>, now: DateTime<Utc>) -> Option<Self> {
        (!windows.is_empty()).then_some(Self { windows, read: now })
    }

    fn codex(output: &str, now: DateTime<Utc>) -> Option<Self> {
        let reply = codex_reply(output)?;
        let result = &reply["result"];
        let limits = Some(&result["rateLimitsByLimitId"]["codex"]).filter(|own| own.is_object()).unwrap_or(&result["rateLimits"]);
        let windows = ["primary", "secondary"].iter().filter_map(|name| {
            let window = &limits[*name];
            Some(Window {
                minutes: window["windowDurationMins"].as_i64(),
                used: percent(window["usedPercent"].as_f64()?),
                resets: window["resetsAt"].as_f64().and_then(|stamp| DateTime::from_timestamp(stamp as i64, 0)),
            })
        });
        Self::of(windows.collect(), now)
    }

    fn minimax(data: &[u8], now: DateTime<Utc>) -> Option<Self> {
        let object: Value = serde_json::from_slice(data).ok()?;
        if object["base_resp"]["status_code"] != 0 {
            return None;
        }
        let plans = object["model_remains"].as_array()?;
        let plan = plans.iter().find(|plan| plan["model_name"] == "general").or(plans.first())?;
        let window = |name: &str, minutes: i64, end: &str| {
            // 1 is running, 2 is used up, and 3 has no limit.
            let status = plan[format!("current_{name}_status")].as_i64();
            let used: f64 = plan[format!("current_{name}_used_percent")].as_str()?.replace('%', "").trim().parse().ok()?;
            (status != Some(3)).then(|| Window {
                minutes: Some(minutes),
                used: if status == Some(2) { 100 } else { percent(used) },
                resets: plan[end].as_f64().filter(|stamp| *stamp > 0.0).and_then(|stamp| DateTime::from_timestamp_millis(stamp as i64)),
            })
        };
        Self::of([window("interval", 300, "end_time"), window("weekly", 10_080, "weekly_end_time")].into_iter().flatten().collect(), now)
    }

    /// Asks the provider. A failed read is no news about the assistant.
    pub fn read(engine: &Engine, agent: Agent) -> Option<Self> {
        match agent {
            Agent::Codex => {
                // Its own task may be renewing the sign-in now, and two at once can end it.
                if !engine.is_ready(Agent::Codex) || engine.is_working(Agent::Codex) {
                    return None;
                }
                let mut command = NativeSignIn::new(engine.clone()).command(Agent::Codex, false, "").ok()?;
                command.arguments = ["app-server", "-c", "cli_auth_credentials_store=\"file\""].map(str::to_string).to_vec();
                command.input = Some(CODEX_REQUEST.to_string());
                command.finished = Some(|output| codex_reply(output).is_some());
                let reply = process::run_login(&command, std::time::Duration::from_secs(20), &AtomicBool::new(false), &|_| {}).ok()?;
                Self::codex(&reply.output, Utc::now())
            }
            Agent::Minimax => {
                let assistant = ApiAssistantStore::new(&engine.root).load(agent).ok()??;
                if !assistant.enabled || !assistant.subscription {
                    return None;
                }
                Self::read_with_key(engine, &engine.secrets.get(&assistant.key_account()).ok()??)
            }
            _ => None,
        }
    }

    /// With a MiniMax plan key that may not be saved yet.
    pub fn read_with_key(engine: &Engine, key: &str) -> Option<Self> {
        let request = HttpRequest::get(MINIMAX_ADDRESS, std::time::Duration::from_secs(20)).header("Authorization", format!("Bearer {key}"));
        let (data, status) = (engine.transport)(request).ok()?;
        if status == 200 { Self::minimax(&data, Utc::now()) } else { None }
    }
}

/// Its reply among the other lines the server writes. None until a whole one is there.
fn codex_reply(output: &str) -> Option<Value> {
    output.lines().filter(|line| line.contains("\"id\"")).filter_map(|line| serde_json::from_str::<Value>(line).ok()).find(|object| object["id"] == 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn now() -> DateTime<Utc> {
        DateTime::from_timestamp(1_798_365_600, 0).unwrap()
    }

    #[test]
    fn codex_numbers_are_read_among_other_lines() {
        let output = concat!(
            r#"{"id":0,"result":{}}"#,
            "\n",
            r#"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":1}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":99.4,"windowDurationMins":300,"resetsAt":1798369200},"secondary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1798700000}}}}}"#
        );
        let limits = PlanLimits::codex(output, now()).unwrap();
        assert_eq!(limits.windows[0], Window { minutes: Some(300), used: 99, resets: DateTime::from_timestamp(1_798_369_200, 0) });
        assert_eq!(limits.used_up(now()).unwrap().minutes, Some(10_080));
        assert!(limits.used_up(now() + Duration::days(30)).is_none(), "it has started over since");
        assert!(PlanLimits::codex(r#"{"id":1,"error":{"message":"signed out"}}"#, now()).is_none());
    }

    #[test]
    fn minimax_numbers_follow_its_status() {
        let body = r#"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"video"},{"model_name":"general","current_interval_status":2,"current_interval_used_percent":"97%","end_time":1798369200000,"current_weekly_status":3,"current_weekly_used_percent":"5%"}]}"#;
        let limits = PlanLimits::minimax(body.as_bytes(), now()).unwrap();
        assert_eq!(limits.windows, [Window { minutes: Some(300), used: 100, resets: DateTime::from_timestamp(1_798_369_200, 0) }]);
        assert!(PlanLimits::minimax(br#"{"base_resp":{"status_code":1004}}"#, now()).is_none());
    }
}
