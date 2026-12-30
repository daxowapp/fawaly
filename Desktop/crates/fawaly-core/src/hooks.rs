//! Answers the hook events of one conversation with the primary, in the shape Claude Code
//! and Codex use, and says the same things to the other programs in theirs. Every failure
//! in here lets the work go on.

use crate::bridge::{Bridge, Standing};
use crate::design;
use crate::engine::{same_or_under, Engine};
use crate::log::TeamJobLog;
use crate::model::{AdvisorMode, Agent, TeamJob, TeamSettings, WorkshopState};
use crate::store::WorkshopStore;
use crate::{paths, Result};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};

/// Edits this small are quicker to make than to explain to a worker.
const SMALL_EDIT_LINES: usize = 5;
const SMALL_EDITS_PER_REQUEST: u32 = 3;
const SESSION_DAYS: i64 = 7;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Held {
    #[default]
    NotYet,
    Refused,
    Asked,
    Allowed,
}

/// What one conversation with the primary has done. Holds no text from it.
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Session {
    started: DateTime<Utc>,
    /// When the user's latest request came in. Each request is its own piece of work.
    request: DateTime<Utc>,
    seen: DateTime<Utc>,
    held: Held,
    /// Files changed without a worker, for the latest request and in total.
    direct: u32,
    direct_total: u32,
    /// The same for interface files, which wait for the design advisor.
    #[serde(default)]
    design_held: Held,
    #[serde(default)]
    interface_edits: u32,
    /// The primary was already sent back once to ask the design advisor.
    #[serde(default)]
    design_reminded: bool,
}

impl Session {
    fn new() -> Self {
        let now = Utc::now();
        Self { started: now, request: now, seen: now, held: Held::NotYet, direct: 0, direct_total: 0, design_held: Held::NotYet, interface_edits: 0, design_reminded: false }
    }

    fn next_request(self) -> Self {
        Self { started: self.started, direct_total: self.direct_total, ..Self::new() }
    }

    /// Work handed over for the latest request. Work from an earlier one still
    /// counts while it runs or waits for this primary's review.
    fn delegated(&self, engine: &Engine) -> Result<Vec<TeamJob>> {
        let mut jobs = TeamJobLog::new(&engine.root).recent(50)?;
        jobs.retain(|job| {
            job.primary.is_some_and(Agent::takes_delegation_rules)
                && !job.by_user
                && job.started >= self.started
                && (job.started >= self.request || job.status == "running" || job.review_required || job.finished.is_some_and(|finished| finished >= self.request))
        });
        Ok(jobs)
    }
}

fn is_design(job: &TeamJob) -> bool {
    job.kind.as_deref() == Some("design")
}

fn sessions_folder(engine: &Engine) -> PathBuf {
    engine.root.join("claude-sessions")
}

fn session_file(engine: &Engine, input: &Value) -> Option<PathBuf> {
    let id = input.get("session_id").and_then(Value::as_str)?;
    let safe = !id.is_empty() && id.len() <= 128 && id.bytes().all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_');
    safe.then(|| sessions_folder(engine).join(format!("{id}.json")))
}

fn load_session(file: &Path) -> Option<Session> {
    serde_json::from_slice(&std::fs::read(file).ok()?).ok()
}

fn save_session(file: &Path, session: &Session) -> Option<()> {
    paths::write_atomic(file, &serde_json::to_vec(session).ok()?).ok()
}

fn forget_old_sessions(engine: &Engine) {
    let Ok(entries) = std::fs::read_dir(sessions_folder(engine)) else { return };
    for entry in entries.flatten() {
        if load_session(&entry.path()).is_none_or(|session| Utc::now() - session.seen > Duration::days(SESSION_DAYS)) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// The real location of a file that may not exist yet.
fn located(path: &Path) -> Option<PathBuf> {
    if !path.is_absolute() {
        return None;
    }
    let mut missing = Vec::new();
    let mut current = path;
    loop {
        if let Ok(real) = dunce::canonicalize(current) {
            return Some(missing.iter().rev().fold(real, |base, name| base.join(name)));
        }
        missing.push(current.file_name()?.to_os_string());
        current = current.parent()?;
    }
}

/// One file an edit would change, whatever its tool calls the fields.
struct Edit {
    path: PathBuf,
    content: String,
    /// The longer side of a replacement. None for a whole file.
    lines: Option<usize>,
}

fn first_text<'a>(part: &'a Map<String, Value>, keys: &[&str]) -> Option<&'a str> {
    keys.iter().find_map(|key| part.get(*key).and_then(Value::as_str))
}

/// Empty when the tool names no file.
fn edits(input: &Value) -> Vec<Edit> {
    const OLD: [&str; 2] = ["old_string", "old_str"];
    const NEW: [&str; 2] = ["new_string", "new_str"];
    const WHOLE: [&str; 4] = ["content", "contents", "file_text", "code_edit"];
    let Some(tool) = input.get("tool_input").and_then(Value::as_object) else { return Vec::new() };
    let folder = Path::new(input.get("cwd").and_then(Value::as_str).unwrap_or_default());
    if let Some(patch) = first_text(tool, &["command", "patch", "input", "patchText"]).filter(|patch| patch.contains("*** Begin Patch")) {
        return patched(patch, folder);
    }
    let Some(path) = first_text(tool, &["file_path", "notebook_path", "path", "filePath", "target_file"]) else { return Vec::new() };
    let parts = std::iter::once(tool).chain(tool.get("edits").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object));
    let content = parts.flat_map(|part| [first_text(part, &WHOLE), first_text(part, &OLD), first_text(part, &NEW)]).flatten().collect::<Vec<_>>().join("\n");
    let lines = match (first_text(tool, &OLD), first_text(tool, &NEW)) {
        (Some(old), Some(new)) if tool.get("replace_all") != Some(&json!(true)) => Some(old.lines().count().max(new.lines().count())),
        _ => None,
    };
    vec![Edit { path: folder.join(path), content, lines }]
}

fn patched(patch: &str, folder: &Path) -> Vec<Edit> {
    let mut edits: Vec<Edit> = Vec::new();
    let (mut removed, mut added) = (0, 0);
    for line in patch.lines() {
        if let Some((mark, path)) = ["*** Update File: ", "*** Add File: ", "*** Delete File: "].iter().find_map(|mark| Some((mark, line.strip_prefix(mark)?))) {
            edits.push(Edit { path: folder.join(path.trim()), content: String::new(), lines: mark.contains("Update").then_some(0) });
            (removed, added) = (0, 0);
        } else if let (Some(edit), Some(sign @ ('+' | '-'))) = (edits.last_mut(), line.chars().next()) {
            edit.content += &line[1..];
            edit.content.push('\n');
            if sign == '+' { added += 1 } else { removed += 1 }
            edit.lines = edit.lines.map(|_| added.max(removed));
        }
    }
    edits
}

fn is_small(input: &Value) -> bool {
    matches!(edits(input).as_slice(), [edit] if edit.lines.is_some_and(|lines| lines <= SMALL_EDIT_LINES))
}

fn is_interface(input: &Value) -> bool {
    edits(input).iter().any(|edit| design::is_interface(&edit.path, &edit.content))
}

fn names(agents: &[Agent]) -> String {
    agents.iter().map(|agent| agent.label()).collect::<Vec<_>>().join(", ")
}

fn context(event: &str, text: &str) -> Value {
    json!({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}})
}

struct Responder<'a> {
    bridge: &'a Bridge,
    primary: Agent,
    state: WorkshopState,
    team: TeamSettings,
}

/// What to do about a file that workers may or may not change.
struct Folder {
    /// None when the folder is not known.
    approved: Option<bool>,
    order: String,
}

impl Responder<'_> {
    /// What the user calls it.
    fn lead(&self) -> &'static str {
        if self.primary == Agent::Claude { "Claude" } else { self.primary.label() }
    }

    fn engine(&self) -> &Engine {
        &self.bridge.engine
    }

    fn say(&self, arabic: String, english: String) -> String {
        if self.state.arabic { arabic } else { english }
    }

    /// Those who may edit a project come first. Where the system lets nobody, the rest
    /// still take work that needs no files.
    fn workers(&self) -> Vec<Agent> {
        let fit = self.bridge.project_workers().unwrap_or_default();
        if fit.is_empty() { self.standing(Standing::Ready) } else { fit }
    }

    fn standing(&self, wanted: Standing) -> Vec<Agent> {
        self.team.workers.iter().copied().filter(|agent| self.bridge.standing(*agent, &self.state).is_ok_and(|standing| standing == wanted)).collect()
    }

    fn respond(&self, event: &str, input: &Value) -> Option<Value> {
        match event {
            "session-start" => Some(self.session_started(input)),
            "prompt" => self.prompt_submitted(input),
            "pre-tool-use" => self.before_edit(input),
            "post-tool-use" => {
                self.after_edit(input);
                None
            }
            "stop" => self.stopped(input),
            _ => None,
        }
    }

    fn session_started(&self, input: &Value) -> Value {
        forget_old_sessions(self.engine());
        // A resumed or compacted conversation keeps what it already did.
        if let Some(file) = session_file(self.engine(), input).filter(|file| load_session(file).is_none()) {
            save_session(&file, &Session::new());
        }
        let (ready, waiting): (Vec<Agent>, Vec<Agent>) = self.team.supporters().into_iter().partition(|agent| self.bridge.is_ready(*agent));
        let workers = self.workers();
        let mut text = String::from("The user set up a Fawaly team in Sudo Interns and wants you to use it. You are its primary agent, and it is reached through the fawaly_team MCP tools.");
        if workers.is_empty() {
            text += " No worker is connected right now, so do the work yourself.";
        } else {
            text += &format!(" Workers ready now: {}.", names(&workers));
            text += " For any request that changes files or needs real investigation, call roster_get and delegate the work before editing anything yourself. Then inspect the changed files, run checks and record a review.";
            if !self.state.allow_direct_edits {
                text += " In projects the user approved, your direct edits are held until you have delegated.";
            }
        }
        if let Some(advisor) = self.team.advisor.filter(|advisor| ready.contains(advisor) && self.state.advisors.mode == AdvisorMode::Important) {
            text += &format!(" Consult {} on your plan before the first project delegation.", advisor.label());
        }
        if let Some(designer) = self.team.designer {
            text += &format!(" {}", self.design_order(designer));
        }
        let folder = self.folder(input);
        if !workers.is_empty() || self.team.designer.is_some() {
            text += &folder.order;
        }
        if !waiting.is_empty() {
            text += &format!(" Not connected: {}. If the user expects them, tell the user to open Sudo Interns and press Fix everything.", names(&waiting));
        }
        let mut reply = context("SessionStart", &text);
        reply["systemMessage"] = json!(self.start_notice(&workers, &waiting, &folder));
        reply
    }

    /// What the user reads when a conversation opens.
    fn start_notice(&self, workers: &[Agent], waiting: &[Agent], folder: &Folder) -> String {
        let (lead, list) = (self.lead(), names(workers));
        let mut notice = if workers.is_empty() {
            self.say(
                "الفواعلي متوصل، بس مفيش حد من الفريق جاهز، فالشغل مش هيتوزّع. افتح التطبيق واضغط «صلّح كل حاجة».".into(),
                "Sudo Interns is connected, but no worker is ready, so no work will be handed over. Open the app and press Fix everything.".into(),
            )
        } else {
            self.say(format!("الفواعلي شغّال. {lead} هيوزّع الشغل على: {list}."), format!("Sudo Interns is on. {lead} will hand work to: {list}."))
        };
        if let Some(designer) = self.team.designer {
            notice += &match self.bridge.designer_problem(self.state.arabic) {
                Some(problem) => {
                    let advice = self.bridge.designer_advice(self.state.arabic);
                    self.say(format!(" ⚠️ مستشار التصميم مش متاح: {problem}. {advice}"), format!(" ⚠️ Your design advisor is not available: {problem}. {advice}"))
                }
                None => self.say(format!(" وشغل التصميم (UI/UX) هيروح لـ{}.", designer.label()), format!(" UI/UX work goes to {}.", designer.label())),
            };
        }
        for (standing, arabic, english) in [
            (Standing::LimitReached, "وصل حد الطلبات اليومي", "Reached its daily request limit"),
            (Standing::Resting, "وصل لحده وواخد راحة مؤقتة", "Resting because it reached a limit"),
            (Standing::PayPerUse, "مش بياخد شغل لأنه بالدفع حسب الاستخدام", "Gets no work because it bills per use"),
        ] {
            let agents = names(&self.standing(standing));
            if !agents.is_empty() {
                notice += &self.say(format!(" {arabic}: {agents}."), format!(" {english}: {agents}."));
            }
        }
        if workers.is_empty() {
            return notice;
        }
        if !waiting.is_empty() {
            notice += &self.say(format!(" مش متوصل: {}.", names(waiting)), format!(" Not connected: {}.", names(waiting)));
        }
        if self.engine().workspaces().is_ok_and(|projects| projects.is_empty()) {
            notice += &self.say(" لسه مفيش فولدر مشروع مسموح للفواعليه يعدّلوا فيه.".into(), " No project folder is approved for workers to edit yet.".into());
        } else if folder.approved == Some(false) {
            notice += &self.say(
                " الفولدر ده لسه مش مسموح للفواعليه يعدّلوا فيه، فهيرجّعوا شغلهم نص بس. اسمح بيه من التطبيق: «فولدر المشروع».".into(),
                " Workers may not edit this folder yet, so they only send text back. Allow it in the app under Project folder.".into(),
            );
        }
        notice
    }

    /// The rule for interface work, or what to do while the design advisor cannot take it.
    fn design_order(&self, designer: Agent) -> String {
        let name = designer.label();
        match self.bridge.designer_problem(false) {
            Some(problem) => format!("The user's design advisor for UI/UX is {name}, and it cannot take work now: {problem}. If this request has a UI or UX part, tell the user so before anything else, and ask whether to wait for it or go on without it. Never do the design silently yourself."),
            None => format!("The user's design advisor is {name}, the reference for UI and UX: screens, components, colours, layout, responsive behaviour, design systems, usability and reviews of how something looks. Split every such part out and hand it over with the fawaly_team delegate tool and kind \"design\", before or while the rest is built. Do not design it yourself or give it to another worker."),
        }
    }

    /// Every request restates the order, because a long conversation forgets its start.
    fn prompt_submitted(&self, input: &Value) -> Option<Value> {
        let file = session_file(self.engine(), input)?;
        let last = load_session(&file).unwrap_or_else(Session::new);
        let (held, design_held) = (last.held, last.design_held);
        // Where no hook can ask the user, the model asked in the chat, and this is the answer.
        let answered = !self.primary.asks_about_edits() && (held == Held::Asked || design_held == Held::Asked);
        let mut session = last.next_request();
        if answered {
            let opened = |held: Held| if held == Held::Asked { Held::Allowed } else { Held::NotYet };
            (session.held, session.design_held) = (opened(held), opened(design_held));
        }
        save_session(&file, &session);
        let consent = if answered {
            " You asked the user whether you may edit files yourself, and your edits are open now. If their message agrees, go on. If it does not, leave the files alone and delegate."
        } else {
            ""
        };
        let workers = self.workers();
        let folder = self.folder(input).order;
        let design = self.team.designer.map(|designer| format!(" {}", self.design_order(designer))).unwrap_or_default();
        if workers.is_empty() {
            let text = if design.is_empty() { consent.trim().to_string() } else { format!("Fawaly is on for this request.{design}{folder}{consent}") };
            return (!text.is_empty()).then(|| context("UserPromptSubmit", &text));
        }
        let together = if workers.len() > 1 && !self.state.delegation_policy.as_ref().is_some_and(|policy| policy.one_at_a_time) {
            " When the pieces do not depend on each other, send them together with delegate_batch, so that several workers run at once."
        } else {
            ""
        };
        let text = format!(
            "Fawaly is on for this request. If it needs file changes or investigation, split it into bounded pieces and hand them to the team with the fawaly_team delegate tool ({}) before doing any of it yourself, then review the results.{together} Answer questions and make one-line changes directly.{design}{folder}{consent}",
            names(&workers)
        );
        Some(context("UserPromptSubmit", &text))
    }

    /// Whether workers may change files where this conversation runs, and what that means
    /// for the primary. Nothing is said when the folder is not known.
    fn folder(&self, input: &Value) -> Folder {
        let Some(path) = input.get("cwd").and_then(Value::as_str).map(Path::new).filter(|path| path.is_absolute()) else { return Folder { approved: None, order: String::new() } };
        match self.project_at(path) {
            Some(project) => Folder {
                approved: Some(true),
                order: format!(" The user approved this project for workers. When a piece creates or changes files, pass cwd {} so that the worker writes them itself.", json!(project)),
            },
            None => Folder { approved: Some(false), order: " The user has not approved this folder for workers, so leave cwd out: they return text and you write the files.".into() },
        }
    }

    fn project_at(&self, path: &Path) -> Option<String> {
        let target = located(path)?;
        self.engine().workspaces().ok()?.into_iter().find(|project| same_or_under(&target, Path::new(project)))
    }

    /// The approved project an edit belongs to.
    fn project(&self, input: &Value) -> Option<String> {
        edits(input).iter().find_map(|edit| self.project_at(&edit.path))
    }

    /// Where a hook cannot put a question to the user, the model does it in the chat. The
    /// user's next message opens the edits.
    fn decision(&self, kind: &str, reason: String) -> Option<Value> {
        let (kind, reason) = if kind == "ask" && !self.primary.asks_about_edits() {
            ("deny", format!("Only the user can allow this. Do not try again and do not use a shell command instead. End your turn by putting this question to the user in the chat, in their language, and wait for the answer: {reason}"))
        } else {
            (kind, reason)
        };
        Some(json!({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": kind, "permissionDecisionReason": reason}}))
    }

    fn insist(&self) -> String {
        let then = if self.primary.asks_about_edits() { " and the user will be asked." } else { ", and you will be told how to ask the user." };
        format!("If this is one small change the user spelled out, make the edit again{then} Do not write the file through a shell command instead.")
    }

    /// Interface files wait for the design advisor. When it cannot take work, the user
    /// decides, so nobody finds out later that the design was made without it.
    fn hold_design(&self, designer: Agent, project: &str, mut session: Session, file: &Path) -> Option<Value> {
        let problem = self.bridge.designer_problem(self.state.arabic);
        let first = session.design_held == Held::NotYet && problem.is_none();
        session.design_held = if first { Held::Refused } else { Held::Asked };
        save_session(file, &session)?;
        let (lead, name) = (self.lead(), designer.label());
        if first {
            return self.decision("deny", format!("This is an interface file, and the user's design advisor, {name}, is the reference for UI/UX. Call the fawaly_team delegate tool with kind \"design\", cwd {} and a precise brief: the screen, its purpose, its states and the constraints. After it has answered you can edit here to build on or fix the result. {}", json!(project), self.insist()));
        }
        let advice = self.bridge.designer_advice(self.state.arabic);
        let question = match problem {
            Some(problem) => self.say(
                format!("⚠️ الفواعلي: مستشار التصميم مش متاح ({problem})، و{lead} عايز يعمل جزء التصميم بنفسه. توافق؟ أو ارفض. {advice}"),
                format!("⚠️ Sudo Interns: your design advisor is not available ({problem}), and {lead} wants to do the design part itself. Allow it? Or decline. {advice}"),
            ),
            None => self.say(
                format!("الفواعلي: {lead} عايز يعدّل واجهة بنفسه من غير ما يرجع لمستشار التصميم ({name}). توافق؟"),
                format!("Sudo Interns: {lead} wants to change an interface itself without your design advisor ({name}). Allow it?"),
            ),
        };
        self.decision("ask", question)
    }

    fn before_edit(&self, input: &Value) -> Option<Value> {
        if self.state.allow_direct_edits {
            return None;
        }
        let project = self.project(input)?;
        let file = session_file(self.engine(), input)?;
        let mut session = load_session(&file).unwrap_or_else(Session::new);
        if is_small(input) && session.direct < SMALL_EDITS_PER_REQUEST {
            return None;
        }
        let delegated = session.delegated(self.engine()).ok()?;
        if let Some(designer) = self.team.designer.filter(|_| is_interface(input)) {
            if session.design_held == Held::Allowed {
                return None;
            }
            if !delegated.iter().any(is_design) {
                return self.hold_design(designer, &project, session, &file);
            }
        }
        if session.held == Held::Allowed || !delegated.is_empty() {
            return None;
        }
        let workers = self.bridge.project_workers().ok().filter(|workers| !workers.is_empty())?;
        let repeated = session.held != Held::NotYet;
        session.held = if repeated { Held::Asked } else { Held::Refused };
        // An edit is never held on a record that could not be kept, or it could be held forever.
        save_session(&file, &session)?;
        let (lead, list) = (self.lead(), names(&workers));
        if repeated {
            return self.decision(
                "ask",
                self.say(
                    format!("الفواعلي: {lead} عايز يعدّل بنفسه من غير ما يوزّع الشغل على الفريق ({list}). توافق؟"),
                    format!("Sudo Interns: {lead} wants to edit this itself instead of delegating to your team ({list}). Allow it?"),
                ),
            );
        }
        self.decision(
            "deny",
            format!("The user's Fawaly team does the editing in this project. Call the fawaly_team delegate tool with cwd {} and a precise brief (ready: {list}), then inspect and review the result. After you have delegated, you can edit here to fix or finish the work. {}", json!(project), self.insist()),
        )
    }

    /// Counts an edit the primary made itself. One that went through after the user was
    /// asked means they agreed, so they are not asked again for the same request.
    fn after_edit(&self, input: &Value) -> Option<()> {
        let file = session_file(self.engine(), input)?;
        self.project(input)?;
        let mut session = load_session(&file)?;
        let agreed = |held: Held| if held == Held::Asked { Held::Allowed } else { held };
        if self.team.designer.is_some() && !is_small(input) && is_interface(input) {
            session.interface_edits += 1;
            session.design_held = agreed(session.design_held);
        }
        session.held = agreed(session.held);
        session.direct += 1;
        session.direct_total += 1;
        session.seen = Utc::now();
        save_session(&file, &session)
    }

    /// Tells the user who did the work. A reply that changed nothing says nothing.
    fn stopped(&self, input: &Value) -> Option<Value> {
        let file = session_file(self.engine(), input)?;
        let mut session = load_session(&file)?;
        let jobs = session.delegated(self.engine()).ok()?;
        let mut missed = String::new();
        if let Some(designer) = self.team.designer.filter(|_| !jobs.iter().any(is_design) && (session.interface_edits > 0 || jobs.iter().any(|job| !job.interface_files.is_empty()))) {
            let problem = self.bridge.designer_problem(self.state.arabic);
            let name = designer.label();
            let open = !self.state.allow_direct_edits && session.design_held != Held::Allowed && !session.design_reminded;
            if problem.is_none() && open && input.get("stop_hook_active") != Some(&json!(true)) {
                session.design_reminded = true;
                // Without a record of it, this could hold the conversation again and again.
                if save_session(&file, &session).is_some() {
                    return Some(json!({"decision": "block", "reason": format!("Interface files changed in this request, and the user's design advisor, {name}, has not seen them. Call the fawaly_team delegate tool with kind \"design\" to review and improve that part, act on what it finds, then finish.")}));
                }
            }
            let why = |word: &str| problem.as_ref().map(|problem| format!("{word}{problem}")).unwrap_or_default();
            missed = self.say(format!(" ⚠️ جزء التصميم ما راحش لمستشار التصميم ({name}){}.", why("، لأن ")), format!(" ⚠️ The design part did not go to your design advisor ({name}){}.", why(", because ")));
        }
        let (lead, direct) = (self.lead(), session.direct);
        let workers = self.shares(&jobs);
        let notice = match (jobs.is_empty(), direct) {
            (true, 0) => return None,
            (true, _) => self.say(format!("الفواعلي: الطلب ده ما اتوزّعش. {lead} عمل {direct} تعديل بنفسه."), format!("Sudo Interns: nothing was handed over for this request. {lead} made {direct} edits itself.")),
            (false, 0) => self.say(format!("الفواعلي: الشغل اتوزّع على {workers}."), format!("Sudo Interns: work was handed to {workers}.")),
            (false, _) => self.say(format!("الفواعلي: الشغل اتوزّع على {workers}. و{lead} عمل {direct} تعديل بنفسه."), format!("Sudo Interns: work was handed to {workers}. {lead} also made {direct} edits itself.")),
        };
        Some(json!({"systemMessage": notice + &missed}))
    }

    /// Who did how much, such as "Kimi × 2, Gemini × 1 (design 1)".
    fn shares(&self, jobs: &[TeamJob]) -> String {
        let mut shares = Vec::new();
        for agent in Agent::ALL {
            let own = jobs.iter().filter(|job| job.worker == agent).count();
            let design = jobs.iter().filter(|job| job.worker == agent && is_design(job)).count();
            if own > 0 {
                let part = if design == 0 { String::new() } else { self.say(format!(" (تصميم {design})"), format!(" (design {design})")) };
                shares.push(format!("{} × {own}{part}", agent.label()));
            }
        }
        shares.join(", ")
    }
}

/// Shown in the app, so the user can tell whether the team is really being used.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Pulse {
    /// None until the primary has opened a conversation with the team connected.
    pub last_seen: Option<DateTime<Utc>>,
    /// Over the past week.
    pub delegated: usize,
    pub direct_edits: u32,
}

pub fn pulse(engine: &Engine) -> Result<Pulse> {
    let sessions: Vec<Session> = std::fs::read_dir(sessions_folder(engine)).into_iter().flatten().flatten().filter_map(|entry| load_session(&entry.path())).collect();
    let since = Utc::now() - Duration::days(SESSION_DAYS);
    let delegated = TeamJobLog::new(&engine.root).since(since)?.iter().filter(|job| job.primary.is_some_and(Agent::takes_delegation_rules) && !job.by_user && job.started >= since).count();
    Ok(Pulse { last_seen: sessions.iter().map(|session| session.seen).max(), delegated, direct_edits: sessions.iter().map(|session| session.direct_total).sum() })
}

/// What to print for a hook event, in Claude Code's shape. None lets the primary carry on.
fn respond(bridge: &Bridge, event: &str, input: &Value) -> Option<Value> {
    let state = WorkshopStore::new(&bridge.engine.root).load().ok()?;
    let primary = bridge.client?;
    let team = state.team.clone().filter(|team| team.primary == primary)?;
    Responder { bridge, primary, state, team }.respond(event, input)
}

/// The engine's answer to `hook` and its arguments, from any program that leads a team.
/// `devin_project` is what Devin puts in a hook's environment.
pub fn reply(engine: Engine, arguments: &[String], input: &[u8], devin_project: Option<&str>) -> Option<Value> {
    reply_with(arguments, input, devin_project, &|client| Bridge::new(engine.clone(), Some(client)))
}

fn reply_with(arguments: &[String], input: &[u8], devin_project: Option<&str>, bridge: &dyn Fn(Agent) -> Bridge) -> Option<Value> {
    // Claude Code's hooks came first and do not name it.
    let (client, event) = match arguments {
        [event] => (Agent::Claude, event.as_str()),
        [client, event] => (Agent::from_raw(client)?, event.as_str()),
        _ => return None,
    };
    // PowerShell puts a mark before the text it hands on.
    let input: Value = serde_json::from_slice(input.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(input)).unwrap_or_default();
    match client {
        Agent::Gemini => Some(gemini_reply(&bridge(client), event, &input).unwrap_or_else(|| json!({}))),
        Agent::Cursor | Agent::Copilot => Some(editor_reply(&bridge(client), client, event, &input, None).unwrap_or_else(|| json!({}))),
        Agent::Devin => editor_reply(&bridge(client), client, event, &input, devin_project),
        // Cursor and Devin also run the hooks they find in Claude Code's settings.
        Agent::Claude if input.get("cursor_version").is_some() || devin_project.is_some() => None,
        Agent::Claude | Agent::Codex => respond(&bridge(client), event, &input),
        _ => None,
    }
}

/// Says the same things to Gemini as to Claude Code, in the shape its hooks use.
fn gemini_reply(bridge: &Bridge, event: &str, input: &Value) -> Option<Value> {
    let text = |key: &str| input.get(key).and_then(Value::as_str);
    // Work by its own subagents belongs to the conversation the user is in.
    let mut translated = json!({"session_id": text("rootConversationId").or(text("conversationId")).unwrap_or_default(), "cwd": input.get("cwd")});
    match event {
        // It runs before every model call. Only the first one of a turn follows a new request.
        "prompt" if input.get("invocationNum").and_then(Value::as_i64).unwrap_or(0) != 0 => return None,
        "stop" => {
            if text("terminationReason") != Some("NO_TOOL_CALL") {
                return None;
            }
            translated["stop_hook_active"] = json!(input.get("continuationActive") == Some(&json!(true)));
        }
        "pre-tool-use" | "post-tool-use" => {
            if event == "post-tool-use" && text("error").is_some_and(|error| !error.is_empty()) {
                return None;
            }
            let mut tool = Map::new();
            for (theirs, ours) in [("Path", "file_path"), ("Content", "content"), ("Target", "old_string"), ("Replacement", "new_string")] {
                if let Some(value) = input.pointer(&format!("/toolCall/args/{theirs}")) {
                    tool.insert(ours.into(), value.clone());
                }
            }
            translated["tool_input"] = Value::Object(tool);
        }
        _ => {}
    }
    let reply = respond(bridge, event, &translated)?;
    let output = |key: &str| reply.pointer(&format!("/hookSpecificOutput/{key}")).and_then(Value::as_str);
    match event {
        "session-start" | "prompt" => {
            let mut message = json!({"systemMessage": output("additionalContext").unwrap_or_default()});
            // Shown to the user, and never read by the model.
            if let Some(notice) = reply.get("systemMessage") {
                message["metadata"] = json!({"user_markdown": notice});
            }
            Some(json!({"injectSteps": [{"systemMessage": message}]}))
        }
        "pre-tool-use" => {
            // A plain "ask" is answered by an earlier "always allow", so the user would not see it.
            let decision = output("permissionDecision")?;
            Some(json!({"decision": if decision == "ask" { "force_ask" } else { decision }, "reason": output("permissionDecisionReason").unwrap_or_default()}))
        }
        "stop" if reply.get("decision") == Some(&json!("block")) => Some(json!({"decision": "continue", "reason": reply.get("reason")})),
        _ => None,
    }
}

/// Says the same things to the editors as to Claude Code, in the shape their hooks use.
fn editor_reply(bridge: &Bridge, client: Agent, event: &str, input: &Value, project: Option<&str>) -> Option<Value> {
    let text = |key: &str| input.get(key).and_then(Value::as_str).filter(|text| !text.is_empty());
    let folder = text("cwd").or_else(|| input.pointer("/workspace_roots/0").and_then(Value::as_str)).or(project);
    let mut translated = json!({"session_id": text("conversation_id").or(text("session_id")).or(text("sessionId")).unwrap_or_default(), "cwd": folder});
    match event {
        "stop" => {
            // Cursor also says when the user interrupted it.
            if text("status").unwrap_or("completed") != "completed" {
                return None;
            }
            let again = input.get("stop_hook_active").and_then(Value::as_bool).unwrap_or_else(|| input.get("loop_count").and_then(Value::as_i64).unwrap_or(0) > 0);
            translated["stop_hook_active"] = json!(again);
        }
        "pre-tool-use" | "post-tool-use" => {
            let value = input.get("tool_input").or_else(|| input.get("toolArgs"));
            translated["tool_input"] = match value {
                // Some versions send the arguments as text.
                Some(Value::String(text)) => serde_json::from_str::<Value>(text).ok().filter(Value::is_object).unwrap_or_else(|| json!({"patch": text})),
                Some(value @ Value::Object(_)) => value.clone(),
                _ => json!({}),
            };
            // An edit whose file cannot be told still belongs to the open folder.
            if let (true, Some(folder)) = (edits(&translated).is_empty(), folder) {
                translated["tool_input"] = json!({"path": folder});
            }
        }
        _ => {}
    }
    let reply = respond(bridge, event, &translated)?;
    let output = |key: &str| reply.pointer(&format!("/hookSpecificOutput/{key}")).and_then(Value::as_str);
    match (event, client) {
        ("session-start" | "prompt", _) => {
            let context = output("additionalContext")?;
            Some(match client {
                Agent::Cursor => json!({"additional_context": context}),
                Agent::Copilot => json!({"additionalContext": context}),
                _ => json!({"hookSpecificOutput": {"hookEventName": output("hookEventName"), "additionalContext": context}}),
            })
        }
        ("pre-tool-use", _) => {
            let (decision, reason) = (output("permissionDecision")?, output("permissionDecisionReason")?);
            Some(match client {
                Agent::Cursor => json!({"permission": decision, "agent_message": reason}),
                Agent::Copilot => json!({"permissionDecision": decision, "permissionDecisionReason": reason}),
                _ => json!({"decision": "block", "reason": reason}),
            })
        }
        ("stop", _) if reply.get("decision") == Some(&json!("block")) => {
            let reason = reply.get("reason");
            Some(if client == Agent::Cursor { json!({"followup_message": reason}) } else { json!({"decision": "block", "reason": reason}) })
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Error;
    use crate::secrets::MemorySecrets;
    use std::sync::Arc;

    struct Fixture {
        _base: tempfile::TempDir,
        bridge: Bridge,
        project: PathBuf,
    }

    fn fixture(ready: bool) -> Fixture {
        let base = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(base.path()).unwrap().join("home");
        let project = home.join("code/demo");
        std::fs::create_dir_all(&project).unwrap();
        let engine = Engine::with(home.join(".local/share/data"), home, Arc::new(MemorySecrets::default()));
        engine.allow_workspace(&project.to_string_lossy()).unwrap();
        let state = WorkshopState { team: Some(TeamSettings { primary: Agent::Claude, advisor: None, workers: vec![Agent::Kimi], designer: None }), ..Default::default() };
        WorkshopStore::new(&engine.root).save(&state).unwrap();
        let bridge = Bridge::with_doubles(engine, Some(Agent::Claude), Arc::new(|_, _| Err(Error::invalid("unused"))), Arc::new(move |_| ready));
        Fixture { _base: base, bridge, project }
    }

    fn respond(bridge: &Bridge, event: &str, input: &[u8]) -> Option<Value> {
        super::respond(bridge, event, &serde_json::from_slice(input).ok()?)
    }

    fn edit(fixture: &Fixture, event: &str, file: &Path) -> Option<String> {
        let input = json!({"session_id": "s-1", "tool_name": "Edit", "tool_input": {"file_path": file}});
        respond(&fixture.bridge, event, input.to_string().as_bytes()).and_then(|value| value.pointer("/hookSpecificOutput/permissionDecision").and_then(Value::as_str).map(str::to_string))
    }

    fn start(fixture: &Fixture) -> Option<Value> {
        respond(&fixture.bridge, "session-start", br#"{"session_id":"s-1"}"#)
    }

    fn hand_over(fixture: &Fixture) {
        let job = TeamJob { status: "failed".into(), finished: Some(Utc::now()), ..TeamJob::new(Some(Agent::Claude), Agent::Kimi, "t") };
        TeamJobLog::new(&fixture.bridge.engine.root).save(&job).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(5));
    }

    fn event(fixture: &Fixture, name: &str) -> Option<Value> {
        respond(&fixture.bridge, name, br#"{"session_id":"s-1"}"#)
    }

    #[test]
    fn a_direct_edit_is_held_until_work_is_delegated() {
        let fixture = fixture(true);
        let file = fixture.project.join("src/new.rs");
        start(&fixture).unwrap();
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("deny"));
        hand_over(&fixture);
        assert_eq!(edit(&fixture, "pre-tool-use", &file), None, "even a failed delegation must not block the work");
        event(&fixture, "prompt").unwrap();
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("deny"), "the next request is new work");
    }

    #[test]
    fn a_few_small_edits_do_not_need_a_worker() {
        let fixture = fixture(true);
        let small = json!({"session_id": "s-1", "tool_input": {"file_path": fixture.project.join("a.txt"), "old_string": "a", "new_string": "b"}}).to_string();
        for _ in 0..SMALL_EDITS_PER_REQUEST {
            assert!(respond(&fixture.bridge, "pre-tool-use", small.as_bytes()).is_none());
            start(&fixture);
            respond(&fixture.bridge, "post-tool-use", small.as_bytes());
        }
        assert!(respond(&fixture.bridge, "pre-tool-use", small.as_bytes()).is_some(), "many small edits are one large one");
    }

    #[test]
    fn the_user_sees_who_did_the_work() {
        let fixture = fixture(true);
        let said = |name: &str| event(&fixture, name).and_then(|value| value["systemMessage"].as_str().map(str::to_string));
        assert!(said("session-start").unwrap().contains("hand work to: Kimi"));
        assert!(pulse(&fixture.bridge.engine).unwrap().last_seen.is_some());
        event(&fixture, "prompt").unwrap();
        assert_eq!(said("stop"), None, "a plain answer needs no report");
        edit(&fixture, "post-tool-use", &fixture.project.join("a.txt"));
        assert!(said("stop").unwrap().contains("nothing was handed over"));
        hand_over(&fixture);
        assert!(said("stop").unwrap().contains("Kimi × 1"));
        let pulse = pulse(&fixture.bridge.engine).unwrap();
        assert_eq!((pulse.delegated, pulse.direct_edits), (1, 1));
        event(&fixture, "prompt").unwrap();
        assert_eq!(said("stop"), None, "each request is reported once");
    }

    #[test]
    fn a_repeated_edit_asks_the_user_until_they_agree() {
        let fixture = fixture(true);
        let file = fixture.project.join("a.txt");
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("deny"));
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("ask"));
        assert_eq!(edit(&fixture, "pre-tool-use", &file).as_deref(), Some("ask"), "no answer yet");
        edit(&fixture, "post-tool-use", &file);
        assert_eq!(edit(&fixture, "pre-tool-use", &file), None);
        start(&fixture);
        assert_eq!(edit(&fixture, "pre-tool-use", &file), None, "a compacted conversation keeps the answer");
    }

    #[test]
    fn edits_the_team_cannot_make_are_never_held() {
        let ready = fixture(true);
        assert_eq!(edit(&ready, "pre-tool-use", &ready.bridge.engine.home.join("notes.txt")), None, "outside an approved project");
        let sibling = ready.project.with_file_name("demo-two").join("a.txt");
        assert_eq!(edit(&ready, "pre-tool-use", &sibling), None);
        let nobody = fixture(false);
        assert_eq!(edit(&nobody, "pre-tool-use", &nobody.project.join("a.txt")), None, "no worker is connected");
        let store = WorkshopStore::new(&ready.bridge.engine.root);
        let mut state = store.load().unwrap();
        state.allow_direct_edits = true;
        store.save(&state).unwrap();
        assert_eq!(edit(&ready, "pre-tool-use", &ready.project.join("a.txt")), None, "switched off in Rules");
        state.allow_direct_edits = false;
        state.team.as_mut().unwrap().primary = Agent::Codex;
        store.save(&state).unwrap();
        assert_eq!(edit(&ready, "pre-tool-use", &ready.project.join("a.txt")), None, "Claude Code is not the primary");
        assert!(respond(&ready.bridge, "pre-tool-use", b"not json").is_none());
    }

    #[test]
    fn a_new_session_is_told_who_is_not_connected() {
        let fixture = fixture(false);
        let reply = start(&fixture).unwrap();
        assert!(reply.pointer("/hookSpecificOutput/additionalContext").unwrap().as_str().unwrap().contains("Not connected: Kimi"));
        assert!(reply["systemMessage"].as_str().unwrap().contains("no worker is ready"), "the user is told too");
        assert!(event(&fixture, "prompt").is_none(), "nobody to hand work to");
        assert!(reply.to_string().len() < 10_000);
    }

    fn with_designer(ready: bool) -> Fixture {
        let mut fixture = fixture(true);
        let store = WorkshopStore::new(&fixture.bridge.engine.root);
        let mut state = store.load().unwrap();
        state.team.as_mut().unwrap().designer = Some(Agent::Gemini);
        store.save(&state).unwrap();
        fixture.bridge = Bridge::with_doubles(fixture.bridge.engine.clone(), Some(Agent::Claude), Arc::new(|_, _| Err(Error::invalid("unused"))), Arc::new(move |agent| ready || agent != Agent::Gemini));
        fixture
    }

    #[test]
    fn interface_files_wait_for_the_design_advisor() {
        let fixture = with_designer(true);
        let page = fixture.project.join("site.css");
        start(&fixture).unwrap();
        assert_eq!(edit(&fixture, "pre-tool-use", &page).as_deref(), Some("deny"));
        hand_over(&fixture);
        assert_eq!(edit(&fixture, "pre-tool-use", &fixture.project.join("a.rs")), None, "other files only wait for a worker");
        assert_eq!(edit(&fixture, "pre-tool-use", &page).as_deref(), Some("ask"), "a worker is not the design advisor");
        let design = TeamJob { status: "completed".into(), kind: Some("design".into()), finished: Some(Utc::now()), ..TeamJob::new(Some(Agent::Claude), Agent::Gemini, "t") };
        TeamJobLog::new(&fixture.bridge.engine.root).save(&design).unwrap();
        assert_eq!(edit(&fixture, "pre-tool-use", &page), None);
        assert!(event(&fixture, "stop").unwrap()["systemMessage"].as_str().unwrap().contains("Gemini × 1 (design 1)"));
    }

    #[test]
    fn design_made_without_its_advisor_is_sent_back_once_and_then_reported() {
        let fixture = with_designer(true);
        start(&fixture).unwrap();
        edit(&fixture, "post-tool-use", &fixture.project.join("site.css"));
        assert_eq!(event(&fixture, "stop").unwrap()["decision"], "block");
        assert!(event(&fixture, "stop").unwrap()["systemMessage"].as_str().unwrap().contains("did not go to your design advisor"));
        let away = with_designer(false);
        start(&away).unwrap();
        assert_eq!(edit(&away, "pre-tool-use", &away.project.join("site.css")).as_deref(), Some("ask"), "the user decides at once while it is away");
        assert!(start(&away).unwrap()["systemMessage"].as_str().unwrap().contains("not available"));
    }

    /// The same edit as each program sends it, held and answered in its own shape.
    #[test]
    fn every_lead_gets_its_answer_in_its_own_shape() {
        let fixture = fixture(true);
        let engine = fixture.bridge.engine.clone();
        let store = WorkshopStore::new(&engine.root);
        let ask = |client: Agent, event: &str, input: &Value| {
            let mut state = store.load().unwrap();
            state.team.as_mut().unwrap().primary = client;
            store.save(&state).unwrap();
            let engine = engine.clone();
            let arguments = if client == Agent::Claude { vec![event.to_string()] } else { vec![client.raw().to_string(), event.to_string()] };
            let bytes = [b"\xEF\xBB\xBF".as_slice(), input.to_string().as_bytes()].concat();
            reply_with(&arguments, &bytes, None, &|client| Bridge::with_doubles(engine.clone(), Some(client), Arc::new(|_, _| Err(Error::invalid("unused"))), Arc::new(|_| true)))
        };
        let file = fixture.project.join("a.txt");
        let folder = &fixture.project;
        let patch = "*** Begin Patch\n*** Add File: b.txt\n+one\n*** End Patch";
        for (client, input, pointer, expected) in [
            (Agent::Claude, json!({"session_id": "c1", "tool_input": {"file_path": file, "content": "x"}}), "/hookSpecificOutput/permissionDecision", "deny"),
            (Agent::Codex, json!({"session_id": "c2", "cwd": folder, "tool_input": {"command": patch}}), "/hookSpecificOutput/permissionDecision", "deny"),
            (Agent::Gemini, json!({"conversationId": "c3", "cwd": folder, "toolCall": {"args": {"Path": "a.txt", "Content": "x"}}}), "/decision", "deny"),
            (Agent::Copilot, json!({"sessionId": "c4", "cwd": folder, "toolArgs": json!({"path": file, "file_text": "x"}).to_string()}), "/permissionDecision", "deny"),
            (Agent::Devin, json!({"session_id": "c5", "cwd": folder, "tool_input": {"file_path": file, "content": "x"}}), "/decision", "block"),
        ] {
            let answer = ask(client, "pre-tool-use", &input).unwrap();
            assert_eq!(answer.pointer(pointer).and_then(Value::as_str), Some(expected), "{client:?} {answer}");
            let again = ask(client, "pre-tool-use", &input).unwrap().to_string();
            assert_eq!(again.contains("Only the user can allow this"), !client.asks_about_edits(), "{client:?}");
        }
        if Agent::Cursor.takes_delegation_rules() {
            let answer = ask(Agent::Cursor, "pre-tool-use", &json!({"conversation_id": "c6", "workspace_roots": [folder], "tool_input": {}})).unwrap();
            assert_eq!(answer["permission"], "deny", "an unknown file belongs to the open folder");
        }
        let told = ask(Agent::Gemini, "session-start", &json!({"conversationId": "c3", "cwd": folder})).unwrap();
        assert!(told.pointer("/injectSteps/0/systemMessage/metadata/user_markdown").is_some());
        assert_eq!(ask(Agent::Gemini, "prompt", &json!({"conversationId": "c3", "invocationNum": 2})), Some(json!({})), "always an object");
        assert!(ask(Agent::Claude, "session-start", &json!({"session_id": "x", "cursor_version": "2"})).is_none(), "another program that reads Claude Code's settings");
        let told = ask(Agent::Codex, "prompt", &json!({"session_id": "c2", "cwd": folder})).unwrap().to_string();
        assert!(told.contains("your edits are open now"), "the answer in the chat opens the edits");
        assert_eq!(ask(Agent::Codex, "pre-tool-use", &json!({"session_id": "c2", "cwd": folder, "tool_input": {"command": patch}})), None);
    }

    #[test]
    fn a_small_patch_counts_as_a_small_edit() {
        let input = |body: &str| json!({"cwd": "/p", "tool_input": {"input": format!("*** Begin Patch\n{body}\n*** End Patch")}});
        assert!(is_small(&input("*** Update File: a.rs\n-one\n+two\n+three")));
        assert!(!is_small(&input("*** Add File: a.rs\n+two")));
        assert!(!is_small(&input("*** Update File: a.rs\n+two\n*** Update File: b.rs\n+two")));
    }
}
