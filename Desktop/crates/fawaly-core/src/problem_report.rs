//! What a user can send when something does not work. The app sends nothing itself: it
//! shows the text, and the user copies it or posts it. It names no project, file, task,
//! account or key, and quotes only messages the app wrote itself.

use crate::engine::Engine;
use crate::health::Issue;
use crate::log::TeamJobLog;
use crate::long_work::LongWorkStatus;
use crate::model::{Agent, TeamJob, WorkshopState};
use crate::store::WorkshopStore;
use crate::Result;
use serde::Serialize;
use url::Url;

const PAGE: &str = "https://github.com/daxowapp/fawaly/issues/new";
/// GitHub refuses much longer addresses.
const LONGEST_ADDRESS: usize = 7_000;
const PARTIAL_EDITS: &str = " Review the workspace for partial edits.";
/// Whole messages of the app. What follows a longer one can quote a service or a project.
const OWN: [&str; 6] = [
    "The worker stopped",
    "The worker exited before returning a result.",
    "The worker exceeded its time limit.",
    "The worker rejected its isolated sign-in. Reconnect it in Services.",
    "Stopped by the user. Review any partial changes before continuing.",
    "The worker answered but did not make the page. Try again.",
];

pub struct ProblemReport {
    pub state: WorkshopState,
    pub issues: Vec<Issue>,
    pub jobs: Vec<TeamJob>,
    pub long_work: Vec<LongWorkStatus>,
    /// Which official tools are here, and whether the app put them there.
    pub tools: Vec<(Agent, Option<bool>)>,
}

#[derive(Clone, Debug, Serialize)]
pub struct Address {
    pub url: String,
    /// False when the report was too long for it, and the user has to paste it.
    pub whole: bool,
}

fn own(message: &str) -> Option<&'static str> {
    let message = message.strip_suffix(PARTIAL_EDITS).unwrap_or(message);
    OWN.into_iter().find(|own| message.starts_with(own))
}

/// The name and version of the system, without the computer's own name.
fn system() -> String {
    if cfg!(target_os = "linux") {
        let text = std::fs::read_to_string("/etc/os-release").unwrap_or_default();
        if let Some(name) = text.lines().find_map(|line| line.strip_prefix("PRETTY_NAME=")) {
            return name.trim_matches('"').to_string();
        }
    }
    if cfg!(windows) { "Windows".into() } else { std::env::consts::OS.into() }
}

impl ProblemReport {
    pub fn read(engine: &Engine, issues: Vec<Issue>) -> Result<Self> {
        let state = WorkshopStore::new(&engine.root).load()?;
        let tools = Agent::NATIVE.into_iter().map(|agent| (agent, engine.executable(agent).map(|path| path.starts_with(dunce::canonicalize(&engine.root).unwrap_or(engine.root.clone()))))).collect();
        Ok(Self { jobs: TeamJobLog::new(&engine.root).recent(50)?, long_work: LongWorkStatus::current(engine, false).unwrap_or_default(), issues, tools, state })
    }

    /// `words` is what the user typed.
    pub fn text(&self, words: &str) -> String {
        let words = words.trim();
        let mut lines: Vec<String> = if words.is_empty() { Vec::new() } else { vec![words.to_string(), String::new()] };
        lines.push(format!("App {}, {}, {}, {}", crate::VERSION, system(), std::env::consts::ARCH, if self.state.arabic { "Arabic" } else { "English" }));
        lines.extend([String::new(), "Team".into()]);
        match &self.state.team {
            Some(team) => {
                lines.push(format!("- Primary: {}", team.primary.label()));
                lines.extend(team.advisor.map(|agent| format!("- Advisor: {}", agent.label())));
                lines.extend(team.designer.map(|agent| format!("- Design advisor: {}", agent.label())));
                let workers = team.workers.iter().map(|agent| agent.label()).collect::<Vec<_>>().join(", ");
                lines.push(format!("- Workers: {}", if workers.is_empty() { "none" } else { &workers }));
                for (agent, by_app) in self.tools.iter().filter(|(agent, _)| team.primary == *agent || team.supporters().contains(agent)) {
                    let place = match by_app {
                        Some(true) => "installed by the app",
                        Some(false) => "installed by the user",
                        None => "not found",
                    };
                    lines.push(format!("- {} tool: {place}", agent.label()));
                }
            }
            None => lines.push("- Not set up yet".into()),
        }
        lines.extend([String::new(), "Check of the system".into()]);
        if self.issues.is_empty() {
            lines.push("- Nothing to settle".into());
        }
        lines.extend(self.issues.iter().map(|issue| format!("- {}{}", issue.problem.name(), issue.agent.map(|agent| format!(" ({})", agent.label())).unwrap_or_default())));
        lines.extend([String::new(), format!("Latest {} tasks", self.jobs.len())]);
        for agent in Agent::ALL {
            let own: Vec<&TeamJob> = self.jobs.iter().filter(|job| job.worker == agent).collect();
            if !own.is_empty() {
                lines.push(format!("- {}: {}, {} with an error", agent.label(), own.len(), own.iter().filter(|job| job.has_failed()).count()));
            }
        }
        for job in self.jobs.iter().filter(|job| job.has_failed()).take(8) {
            let said = job.result.as_deref().and_then(own).unwrap_or("an error in the service's own words, left out here");
            lines.push(format!("- {} {}: {said}", job.started.format("%Y-%m-%dT%H:%M:%SZ"), job.worker.label()));
        }
        if !self.long_work.is_empty() {
            lines.extend([String::new(), "Long work".into()]);
        }
        for item in self.long_work.iter().take(5) {
            let waiting = item.reason.map(|reason| format!(", waiting ({reason:?})")).unwrap_or_default();
            lines.push(format!("- {}: {} of {} parts, {} failed{waiting}", item.label, item.progress.done, item.progress.total, item.progress.failed));
        }
        lines.join("\n")
    }

    /// A new, unsent issue with the report in it.
    pub fn address(&self, words: &str) -> Address {
        let address = |body: &str| Url::parse_with_params(PAGE, [("body", body)]).map(String::from).unwrap_or_else(|_| PAGE.to_string());
        let full = address(&format!("```\n{}\n```", self.text(words)));
        if full.len() <= LONGEST_ADDRESS {
            return Address { url: full, whole: true };
        }
        Address { url: address("Paste the report here. The app copied it for you."), whole: false }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{team, Harness};

    #[test]
    fn it_names_no_project_and_quotes_no_service() {
        let harness = Harness::new(team());
        let log = TeamJobLog::new(&harness.engine.root);
        for result in ["The service said: account mona@example.com is blocked", "The worker exceeded its time limit. Review the workspace for partial edits."] {
            log.save(&TeamJob { status: "failed".into(), result: Some(result.into()), ..TeamJob::new(Some(Agent::Claude), Agent::Kimi, "Secret plan") }).unwrap();
        }
        let report = ProblemReport::read(&harness.engine, Vec::new()).unwrap();
        let text = report.text("It stops.");
        assert!(text.starts_with("It stops.\n\nApp "));
        assert!(text.contains("- Kimi: 2, 2 with an error") && text.contains("exceeded its time limit"));
        for private in ["mona", "Secret", "code/demo", harness.engine.home.to_str().unwrap()] {
            assert!(!text.contains(private), "{private}");
        }
        assert!(report.address("").whole);
        let long = report.address(&"x".repeat(9_000));
        assert!(!long.whole && long.url.len() < LONGEST_ADDRESS);
    }
}
