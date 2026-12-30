use crate::{Error, Result};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;
use uuid::Uuid;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum Agent {
    #[serde(rename = "codex")]
    Codex,
    #[serde(rename = "claude")]
    Claude,
    #[serde(rename = "kimi")]
    Kimi,
    #[serde(rename = "gemini")]
    Gemini,
    #[serde(rename = "zai")]
    Zai,
    #[serde(rename = "minimax")]
    Minimax,
    #[serde(rename = "deepseek")]
    Deepseek,
    #[serde(rename = "geminiAPI")]
    GeminiApi,
    #[serde(rename = "openrouter")]
    Openrouter,
    #[serde(rename = "anthropicAPI")]
    AnthropicApi,
    #[serde(rename = "openAIAPI")]
    OpenAiApi,
    #[serde(rename = "ollama")]
    Ollama,
    #[serde(rename = "lmstudio")]
    Lmstudio,
    // Programs that only lead a team. They take no work, so `ALL` leaves them out.
    #[serde(rename = "cursor")]
    Cursor,
    #[serde(rename = "copilot")]
    Copilot,
    #[serde(rename = "devin")]
    Devin,
    #[serde(rename = "zed")]
    Zed,
    #[serde(rename = "other")]
    Other,
}

impl Agent {
    /// Everyone who can take work.
    pub const ALL: [Agent; 13] = [
        Agent::Codex,
        Agent::Claude,
        Agent::Kimi,
        Agent::Gemini,
        Agent::Zai,
        Agent::Minimax,
        Agent::Deepseek,
        Agent::GeminiApi,
        Agent::Openrouter,
        Agent::AnthropicApi,
        Agent::OpenAiApi,
        Agent::Ollama,
        Agent::Lmstudio,
    ];
    pub const NATIVE: [Agent; 4] = [Agent::Codex, Agent::Claude, Agent::Kimi, Agent::Gemini];
    pub const LEAD_ONLY: [Agent; 5] = [Agent::Cursor, Agent::Copilot, Agent::Devin, Agent::Zed, Agent::Other];
    pub const PRIMARY: [Agent; 8] = [Agent::Codex, Agent::Claude, Agent::Gemini, Agent::Cursor, Agent::Copilot, Agent::Devin, Agent::Zed, Agent::Other];

    pub fn raw(self) -> &'static str {
        match self {
            Agent::Codex => "codex",
            Agent::Claude => "claude",
            Agent::Kimi => "kimi",
            Agent::Gemini => "gemini",
            Agent::Zai => "zai",
            Agent::Minimax => "minimax",
            Agent::Deepseek => "deepseek",
            Agent::GeminiApi => "geminiAPI",
            Agent::Openrouter => "openrouter",
            Agent::AnthropicApi => "anthropicAPI",
            Agent::OpenAiApi => "openAIAPI",
            Agent::Ollama => "ollama",
            Agent::Lmstudio => "lmstudio",
            Agent::Cursor => "cursor",
            Agent::Copilot => "copilot",
            Agent::Devin => "devin",
            Agent::Zed => "zed",
            Agent::Other => "other",
        }
    }

    /// The program's name on the user's computer.
    pub fn command(self) -> &'static str {
        if self == Agent::Gemini { "agy" } else { self.raw() }
    }

    pub fn provider_id(self) -> String {
        format!("{}-official", self.raw())
    }

    pub fn label(self) -> &'static str {
        match self {
            Agent::Codex => "Codex",
            Agent::Claude => "Claude Code",
            Agent::Kimi => "Kimi",
            Agent::Gemini => "Gemini",
            Agent::Zai => "Z.AI (GLM)",
            Agent::Minimax => "MiniMax",
            Agent::Deepseek => "DeepSeek",
            Agent::GeminiApi => "Gemini API",
            Agent::Openrouter => "OpenRouter",
            Agent::AnthropicApi => "Anthropic-compatible API",
            Agent::OpenAiApi => "OpenAI-compatible API",
            Agent::Ollama => "Ollama",
            Agent::Lmstudio => "LM Studio",
            Agent::Cursor => "Cursor (Grok Build)",
            Agent::Copilot => "VS Code (Copilot)",
            Agent::Devin => "Devin Desktop (Windsurf)",
            Agent::Zed => "Zed",
            Agent::Other => "MCP app",
        }
    }

    pub fn is_native(self) -> bool {
        Self::NATIVE.contains(&self)
    }

    pub fn is_primary(self) -> bool {
        Self::PRIMARY.contains(&self)
    }

    pub fn is_lead_only(self) -> bool {
        Self::LEAD_ONLY.contains(&self)
    }

    /// Primaries whose hooks can hold an edit until the team has the work. The others only
    /// get instructions, and a model can skip those. Cursor is one of them on Windows: there
    /// it wraps each hook in a script that some shells refuse, and then blocks every edit.
    pub fn takes_delegation_rules(self) -> bool {
        self.is_primary() && !matches!(self, Agent::Zed | Agent::Other) && !(cfg!(windows) && self == Agent::Cursor)
    }

    /// Whether a hook can put a question to the user about one edit. In the others the edit
    /// is refused, and the model asks in the chat.
    pub fn asks_about_edits(self) -> bool {
        matches!(self, Agent::Claude | Agent::Gemini | Agent::Copilot)
    }

    /// Seconds a tool call may take before the program stops waiting for its answer. None
    /// where this app sets a longer limit itself, or the program waits long enough.
    pub fn patience(self) -> Option<u64> {
        match self {
            // Zed waits ten minutes at most, whatever its settings ask for.
            Agent::Zed => Some(580),
            // Most programs built on the official MCP libraries stop after a minute.
            Agent::Devin | Agent::Other => Some(50),
            _ => None,
        }
    }

    pub fn billing(self) -> &'static str {
        if self.is_native() {
            "subscription"
        } else if matches!(self, Agent::Ollama | Agent::Lmstudio) {
            "local_endpoint"
        } else {
            "provider_account"
        }
    }

    pub fn from_provider(value: &str) -> Option<Agent> {
        Self::ALL.iter().copied().find(|agent| agent.provider_id() == value || agent.raw() == value)
    }

    pub fn from_raw(value: &str) -> Option<Agent> {
        Self::ALL.iter().chain(&Self::LEAD_ONLY).copied().find(|agent| agent.raw() == value)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AdvisorMode {
    Off,
    #[default]
    OnRequest,
    Important,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdvisorSeat {
    pub provider: String,
    pub model: String,
    pub enabled: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AdvisorSettings {
    pub mode: AdvisorMode,
    pub max_rounds: u32,
    pub timeout_minutes: u64,
    pub seats: Vec<AdvisorSeat>,
}

impl Default for AdvisorSettings {
    fn default() -> Self {
        Self { mode: AdvisorMode::OnRequest, max_rounds: 3, timeout_minutes: 2, seats: Vec::new() }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TeamSettings {
    pub primary: Agent,
    pub advisor: Option<Agent>,
    pub workers: Vec<Agent>,
    /// The UI/UX specialist who gets every interface part. It may hold another role as
    /// well, but it is never the primary. None in teams saved before the role existed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub designer: Option<Agent>,
}

/// A role filled from the team screen. The primary is chosen in setup, which connects it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    Advisor,
    Designer,
    Worker,
}

impl TeamSettings {
    pub fn validate(&self) -> Result<()> {
        let mut seen = self.workers.clone();
        seen.sort();
        seen.dedup();
        let unique = seen.len() == self.workers.len();
        let separated = self.advisor != Some(self.primary)
            && self.designer != Some(self.primary)
            && !self.workers.contains(&self.primary)
            && self.advisor.is_none_or(|advisor| !self.workers.contains(&advisor));
        let takes_work = self.workers.iter().chain(&self.advisor).chain(&self.designer).all(|agent| !agent.is_lead_only());
        if self.primary.is_primary() && unique && separated && takes_work {
            Ok(())
        } else {
            Err(Error::invalid("Choose a different agent for each team role."))
        }
    }

    pub fn supporters(&self) -> Vec<Agent> {
        Agent::ALL.iter().copied().filter(|agent| self.advisor == Some(*agent) || self.designer == Some(*agent) || self.workers.contains(agent)).collect()
    }

    /// Everyone who can be given a task, each once.
    pub fn task_takers(&self) -> Vec<Agent> {
        let mut takers = self.workers.clone();
        takers.extend(self.designer.filter(|designer| !self.workers.contains(designer)));
        takers
    }

    pub fn assign(&mut self, agent: Agent, role: Role) {
        match role {
            Role::Advisor => {
                self.advisor = Some(agent);
                self.workers.retain(|worker| *worker != agent);
            }
            Role::Designer => self.designer = Some(agent),
            Role::Worker if !self.workers.contains(&agent) => self.workers.push(agent),
            Role::Worker => {}
        }
    }

    pub fn remove(&mut self, agent: Agent, role: Role) {
        match role {
            Role::Advisor => self.advisor = self.advisor.filter(|advisor| *advisor != agent),
            Role::Designer => self.designer = self.designer.filter(|designer| *designer != agent),
            Role::Worker => self.workers.retain(|worker| *worker != agent),
        }
    }
}

pub const TASK_KINDS: [&str; 5] = ["general", "code", "research", "review", "design"];
/// The kinds with an order of workers. Design work belongs to one person.
pub const ORDERED_KINDS: [&str; 4] = ["general", "code", "research", "review"];

/// A kind this app knows. Anything else counts as general.
pub fn known_kind(kind: Option<&str>) -> Option<&'static str> {
    TASK_KINDS.into_iter().find(|known| Some(*known) == kind)
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DelegationPolicy {
    pub timeout_seconds: u64,
    /// Only assigned workers may appear here. An empty order uses the saved team order.
    pub orders: BTreeMap<String, Vec<Agent>>,
    /// The user wants one worker at a time. Otherwise the primary may split work that
    /// divides well between several.
    pub one_at_a_time: bool,
}

impl Default for DelegationPolicy {
    fn default() -> Self {
        Self { timeout_seconds: 900, orders: BTreeMap::new(), one_at_a_time: false }
    }
}

impl DelegationPolicy {
    pub fn validate(&self, team: Option<&TeamSettings>) -> Result<()> {
        let valid_orders = self.orders.iter().all(|(kind, order)| {
            let mut unique = order.clone();
            unique.sort();
            unique.dedup();
            ORDERED_KINDS.contains(&kind.as_str()) && unique.len() == order.len() && order.iter().all(|agent| team.is_some_and(|team| team.workers.contains(agent)))
        });
        if (1..=3600).contains(&self.timeout_seconds) && valid_orders {
            Ok(())
        } else {
            Err(Error::invalid("Choose a timeout from 1 to 3600 seconds and an order of assigned workers."))
        }
    }

    pub fn workers(&self, kind: Option<&str>, team: &TeamSettings) -> Vec<Agent> {
        let kind = known_kind(kind).unwrap_or("general");
        if let ("design", Some(designer)) = (kind, team.designer) {
            return vec![designer];
        }
        let order = self.orders.get(if kind == "design" { "general" } else { kind }).cloned().unwrap_or_default();
        let mut order: Vec<Agent> = order.into_iter().filter(|agent| team.workers.contains(agent)).collect();
        // A worker who joined after the order was saved goes last.
        order.extend(team.workers.iter().filter(|agent| !order.contains(agent)).copied().collect::<Vec<_>>());
        order
    }

    /// One of the team's workers earlier or later, and the general order that goes with it.
    pub fn move_worker(&mut self, team: &mut TeamSettings, worker: Agent, earlier: bool) {
        let mut order = self.workers(None, team);
        let Some(index) = order.iter().position(|agent| *agent == worker) else { return };
        let target = if earlier { index.checked_sub(1) } else { Some(index + 1).filter(|next| *next < order.len()) };
        let Some(target) = target else { return };
        order.swap(index, target);
        if self.orders.contains_key("general") {
            self.orders.insert("general".to_string(), order.clone());
        }
        team.workers = order;
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Appearance {
    #[default]
    System,
    Light,
    Dark,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct WorkshopState {
    /// Of the file's format. None in files from before it was saved.
    pub version: Option<u32>,
    pub arabic: bool,
    pub advisors: AdvisorSettings,
    pub onboarding_version: Option<u32>,
    pub team: Option<TeamSettings>,
    pub project_directory: Option<PathBuf>,
    pub kimi_region: Option<String>,
    pub worker_models: BTreeMap<String, String>,
    pub delegation_policy: Option<DelegationPolicy>,
    pub appearance: Appearance,
    /// Whether workers billed per use may take tasks. None until the user decides, and until
    /// then they take none.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub allow_paid_workers: Option<bool>,
    /// The same question as versions before 1.2.1 asked it. Only read, for its yes.
    #[serde(skip_serializing)]
    pub allow_paid_fallback: bool,
    /// Off by default: Claude Code hands work to the team before editing a project itself.
    pub allow_direct_edits: bool,
    /// The primary is a desktop app with a sign-in of its own, so its command's does not matter.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub uses_desktop_primary: bool,
    /// When each assistant last answered a test the user asked for.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub tested_assistants: BTreeMap<String, DateTime<Utc>>,
    /// Off by default: Kimi on Windows has no enforceable file boundary.
    pub allow_unconfined_windows_kimi: bool,
    /// Off by default: without Landlock, native workers cannot edit a project.
    pub allow_unconfined_linux_workers: bool,
    /// What the user has dealt with, so that it is not asked about again.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub settled: Vec<String>,
}

impl WorkshopState {
    /// A yes the user already gave to an earlier version still counts.
    pub fn paid_workers_allowed(&self) -> bool {
        self.allow_paid_workers.unwrap_or(self.allow_paid_fallback)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReviewDecision {
    Accepted,
    ChangesRequested,
    Rejected,
}

impl ReviewDecision {
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "accepted" => Some(Self::Accepted),
            "changes_requested" => Some(Self::ChangesRequested),
            "rejected" => Some(Self::Rejected),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TeamReview {
    pub decision: ReviewDecision,
    pub primary: Agent,
    pub summary: String,
    pub verification: String,
    pub score: Option<u8>,
    pub created: DateTime<Utc>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TeamJob {
    pub id: Uuid,
    pub primary: Option<Agent>,
    pub worker: Agent,
    pub title: String,
    pub status: String,
    pub started: DateTime<Utc>,
    pub finished: Option<DateTime<Utc>>,
    pub result: Option<String>,
    pub review_required: bool,
    #[serde(default)]
    pub reviews: Vec<TeamReview>,
    #[serde(default)]
    pub confinement: Option<String>,
    #[serde(default)]
    pub git_changes: Vec<String>,
    /// The project was too large to check every .git file.
    #[serde(default)]
    pub git_scan_incomplete: bool,
    /// Project files that changed while the worker ran. None when it is not known.
    #[serde(default)]
    pub changed_files: Option<Vec<String>>,
    /// How many changed in all, because the list is cut.
    #[serde(default)]
    pub changed_file_count: Option<usize>,
    /// The seconds the worker was given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timeout: Option<u64>,
    /// The worker itself ended with an error. A project task then still waits for a review,
    /// so its status alone does not say so. None in records from before it was saved.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failed: Option<bool>,
    /// The kind of work the primary asked for.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    /// Interface files among the changed ones.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub interface_files: Vec<String>,
    /// Its place in a request that was split between workers.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub part: Option<JobPart>,
    /// Who had this task before, and who took it over when this worker could not finish it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub taken_from: Option<Agent>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub handed_to: Option<Agent>,
    /// The user sent it from the app, not through the primary.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub by_user: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct JobPart {
    pub batch: Uuid,
    pub number: usize,
    pub of: usize,
}

impl TeamJob {
    pub fn new(primary: Option<Agent>, worker: Agent, title: impl Into<String>) -> Self {
        Self {
            id: Uuid::new_v4(),
            primary,
            worker,
            title: title.into(),
            status: "running".to_string(),
            started: Utc::now(),
            finished: None,
            result: None,
            review_required: false,
            reviews: Vec::new(),
            confinement: None,
            git_changes: Vec::new(),
            git_scan_incomplete: false,
            changed_files: None,
            changed_file_count: None,
            timeout: None,
            failed: None,
            kind: None,
            interface_files: Vec::new(),
            part: None,
            taken_from: None,
            handed_to: None,
            by_user: false,
        }
    }

    pub fn latest_review(&self) -> Option<&TeamReview> {
        self.reviews.last()
    }

    /// It runs past the time its worker was given.
    pub fn is_stuck(&self, now: DateTime<Utc>) -> bool {
        self.status == "running" && now - self.started > chrono::Duration::seconds(self.timeout.unwrap_or(3600) as i64 + 300)
    }

    pub fn has_failed(&self) -> bool {
        self.failed.unwrap_or(false) || matches!(self.status.as_str(), "failed" | "interrupted")
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConsultReason {
    UserRequest,
    Plan,
    RiskyChange,
    DisputedReview,
}

impl ConsultReason {
    pub const NAMES: [&'static str; 4] = ["user_request", "plan", "risky_change", "disputed_review"];
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "user_request" => Some(Self::UserRequest),
            "plan" => Some(Self::Plan),
            "risky_change" => Some(Self::RiskyChange),
            "disputed_review" => Some(Self::DisputedReview),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConsultDecision {
    Adopted,
    Partly,
    Rejected,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConsultStatus {
    Open,
    Closed,
    NoDecision,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConsultRound {
    pub index: usize,
    pub prompt: String,
    pub advice: String,
    pub truncated: bool,
    pub status: String,
    pub started_at: DateTime<Utc>,
    pub finished_at: DateTime<Utc>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConsultRecord {
    pub id: Uuid,
    pub caller: Agent,
    pub reason: ConsultReason,
    pub provider: String,
    pub model: String,
    pub requested_model: Option<String>,
    pub model_pinned: bool,
    pub mode_at_start: AdvisorMode,
    pub question: String,
    /// Only a fingerprint and size of the shared context are kept.
    #[serde(rename = "contextSHA256")]
    pub context_sha256: Option<String>,
    pub context_bytes: usize,
    pub rounds: Vec<ConsultRound>,
    pub status: ConsultStatus,
    pub decision: Option<ConsultDecision>,
    pub summary: Option<String>,
    pub created: DateTime<Utc>,
    pub updated: DateTime<Utc>,
    /// What limited the advisor's latest round. Left out when absent, so a
    /// record saved before this field still matches its stored text on update.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub confinement: Option<String>,
}

pub const ADVICE_LIMIT: usize = 64 * 1024;

/// Truncates on a character boundary.
pub fn cap_text(text: &str, limit: usize) -> (String, bool) {
    if text.len() <= limit {
        return (text.to_string(), false);
    }
    let mut end = limit;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    (text[..end].to_string(), true)
}

pub fn valid_model(value: &str) -> bool {
    let mut characters = value.chars();
    let starts_well = characters.next().is_some_and(|c| c.is_ascii_alphanumeric());
    starts_well
        && value.len() <= 128
        && characters.all(|c| c.is_ascii_alphanumeric() || "._:/[]-".contains(c))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn team_rejects_duplicate_roles() {
        let team = TeamSettings { primary: Agent::Codex, advisor: Some(Agent::Claude), workers: vec![Agent::Claude], designer: None };
        assert!(team.validate().is_err());
        let team = TeamSettings { primary: Agent::Kimi, advisor: None, workers: vec![], designer: None };
        assert!(team.validate().is_err());
        let team = TeamSettings { primary: Agent::Claude, advisor: Some(Agent::Codex), workers: vec![Agent::Kimi, Agent::Zai], designer: Some(Agent::Zai) };
        assert!(team.validate().is_ok());
    }

    #[test]
    fn agent_wire_names_match_the_mac_engine() {
        assert_eq!(serde_json::to_string(&Agent::AnthropicApi).unwrap(), "\"anthropicAPI\"");
        assert_eq!(Agent::from_provider("openrouter-official"), Some(Agent::Openrouter));
        assert_eq!(Agent::from_provider("kimi"), Some(Agent::Kimi));
        assert_eq!(serde_json::to_string(&AdvisorMode::OnRequest).unwrap(), "\"on_request\"");
    }

    #[test]
    fn caps_text_on_a_character_boundary() {
        let (text, truncated) = cap_text("فواعلي", 3);
        assert!(truncated);
        assert_eq!(text, "ف");
    }

    #[test]
    fn model_ids_are_bounded() {
        assert!(valid_model("nvidia/nemotron-3.5-lightning:free"));
        assert!(!valid_model("bad model"));
        assert!(!valid_model("-leading"));
    }

    #[test]
    fn programs_that_only_lead_take_no_work() {
        let team = TeamSettings { primary: Agent::Cursor, advisor: None, workers: vec![Agent::Kimi], designer: None };
        assert!(team.validate().is_ok());
        assert!(TeamSettings { workers: vec![Agent::Zed], ..team.clone() }.validate().is_err());
        assert!(TeamSettings { designer: Some(Agent::Cursor), ..team }.validate().is_err());
        assert_eq!(Agent::from_provider("cursor"), None);
        assert_eq!(Agent::from_raw("other"), Some(Agent::Other));
        assert_eq!(serde_json::to_string(&Agent::GeminiApi).unwrap(), "\"geminiAPI\"");
    }

    #[test]
    fn design_goes_to_the_designer_and_orders_follow_a_move() {
        let mut team = TeamSettings { primary: Agent::Claude, advisor: None, workers: vec![Agent::Kimi, Agent::Zai], designer: Some(Agent::Gemini) };
        let mut policy = DelegationPolicy::default();
        assert_eq!(policy.workers(Some("design"), &team), [Agent::Gemini]);
        assert_eq!(team.task_takers(), [Agent::Kimi, Agent::Zai, Agent::Gemini]);
        policy.move_worker(&mut team, Agent::Zai, true);
        policy.move_worker(&mut team, Agent::Zai, true);
        assert_eq!(policy.workers(None, &team), [Agent::Zai, Agent::Kimi]);
        team.designer = None;
        assert_eq!(policy.workers(Some("design"), &team), [Agent::Zai, Agent::Kimi]);
    }

    #[test]
    fn a_yes_to_paid_fallback_is_still_a_yes() {
        let old: WorkshopState = serde_json::from_str(r#"{"allowPaidFallback":true}"#).unwrap();
        assert!(old.paid_workers_allowed());
        assert!(!WorkshopState::default().paid_workers_allowed());
        assert!(!WorkshopState { allow_paid_workers: Some(false), ..old }.paid_workers_allowed());
    }
}
