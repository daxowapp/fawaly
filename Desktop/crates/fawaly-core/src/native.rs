use crate::api_worker::ApiWorker;
use crate::confine::{self, Confinement};
use crate::engine::Engine;
use crate::model::{cap_text, valid_model, Agent, ADVICE_LIMIT};
use crate::process::{self, WorkerSpec};
use crate::store::{ApiAssistant, ApiAssistantStore, WorkshopStore};
use crate::{gemini, paths, skills, Error, Result};
use serde_json::Value;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;

const PROMPT_LIMIT: usize = 120 * 1024;

/// What a launched worker left behind. A launch that fails still reports its
/// limit and any .git changes, so a failing worker cannot hide them.
#[derive(Debug)]
pub struct WorkerOutcome {
    pub answer: Result<String>,
    pub confinement: Confinement,
    pub git_changes: Vec<String>,
    pub git_scan_incomplete: bool,
}

pub struct Invocation {
    pub arguments: Vec<String>,
    pub environment: Vec<(String, String)>,
}

#[derive(Default)]
pub struct InvocationOptions<'a> {
    pub workspace: Option<&'a Path>,
    pub claude_home: Option<PathBuf>,
    pub kimi_home: Option<PathBuf>,
    pub model: Option<String>,
    pub plan: Option<Plan>,
    /// How often Claude Code repeats a refused request.
    pub retries: Option<u32>,
}

/// Another provider's subscription, used through Claude Code as that provider's
/// own instructions describe.
pub struct Plan {
    pub agent: Agent,
    pub key: String,
    pub model: String,
}

impl Plan {
    fn environment(&self) -> Result<Vec<(String, String)>> {
        let (base, _) = ApiAssistant::plan(self.agent).ok_or_else(|| Error::invalid("This service has no subscription plan the app can use."))?;
        let small = if self.agent == Agent::Zai { "glm-5.3-flash[1m]" } else { &self.model };
        let values = [
            ("ANTHROPIC_BASE_URL", base),
            ("ANTHROPIC_AUTH_TOKEN", &self.key),
            ("ANTHROPIC_DEFAULT_HAIKU_MODEL", small),
            ("ANTHROPIC_DEFAULT_SONNET_MODEL", &self.model),
            ("ANTHROPIC_DEFAULT_OPUS_MODEL", &self.model),
            ("API_TIMEOUT_MS", "3000000"),
            ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1"),
        ];
        Ok(values.into_iter().map(|(name, value)| (name.to_string(), value.to_string())).collect())
    }
}

fn strings(values: &[&str]) -> Vec<String> {
    values.iter().map(ToString::to_string).collect()
}

pub fn invocation(engine: &Engine, agent: Agent, directory: &Path, options: InvocationOptions<'_>) -> Result<Invocation> {
    let directory_text = directory.to_string_lossy().to_string();
    let mut environment = process::base_environment(&engine.home);
    environment.push(("DELEGATE_WORKER_DEPTH".into(), "1".into()));
    environment.push(("TMPDIR".into(), directory_text.clone()));
    environment.push(("TEMP".into(), directory_text.clone()));
    environment.push(("TMP".into(), directory_text.clone()));
    let workspace_text = options.workspace.map(|path| path.to_string_lossy().to_string());
    let mut arguments;
    match agent {
        Agent::Codex => {
            environment.push(("CODEX_HOME".into(), engine.auth_dir(Agent::Codex).to_string_lossy().to_string()));
            arguments = strings(&["-a", "never", "exec", "--ignore-user-config", "--ephemeral", "--skip-git-repo-check", "--sandbox"]);
            arguments.push(if options.workspace.is_some() { "workspace-write" } else { "read-only" }.to_string());
            arguments.extend(strings(&[
                "--json",
                "--disable",
                "hooks",
                "--disable",
                "plugins",
                "--disable",
                "multi_agent",
                "--disable",
                "skill_search",
                "-c",
                "cli_auth_credentials_store=\"file\"",
                "-c",
                "web_search=\"disabled\"",
                "--output-last-message",
            ]));
            arguments.push(directory.join("final.txt").to_string_lossy().to_string());
            if options.workspace.is_none() {
                arguments.extend(strings(&["--disable", "shell_tool", "--disable", "unified_exec"]));
            }
            if let Some(workspace) = &workspace_text {
                arguments.extend(["--add-dir".to_string(), workspace.clone()]);
            }
            arguments.push("-".to_string());
        }
        Agent::Kimi => {
            if options.kimi_home.is_none() {
                return Err(Error::invalid("Open Services in Sudo Interns and connect Kimi."));
            }
            // Kimi watches its home for settings; keep that inside the private folder.
            environment.retain(|(key, _)| key != "HOME" && key != "USERPROFILE");
            environment.push(("HOME".into(), directory_text.clone()));
            environment.push(("USERPROFILE".into(), directory_text.clone()));
            environment.push(("KIMI_CODE_HOME".into(), directory.join("kimi-config").to_string_lossy().to_string()));
            environment.push(("KIMI_DISABLE_TELEMETRY".into(), "1".into()));
            arguments = vec![
                "--agent-file".to_string(),
                directory.join("fawaly-worker.md").to_string_lossy().to_string(),
                "--skills-dir".to_string(),
                directory.join("empty-skills").to_string_lossy().to_string(),
                "--output-format".to_string(),
                "stream-json".to_string(),
                "--prompt".to_string(),
                "Read brief.txt in the current directory and complete that assignment for the primary agent.".to_string(),
            ];
            if let Some(workspace) = &workspace_text {
                arguments.extend(["--add-dir".to_string(), workspace.clone()]);
            }
        }
        Agent::Claude => {
            if let Some(plan) = &options.plan {
                environment.extend(plan.environment()?);
            } else if options.claude_home.is_none() {
                return Err(Error::invalid("Open Services in Sudo Interns and connect Claude Code."));
            }
            if let Some(retries) = options.retries {
                environment.push(("CLAUDE_CODE_MAX_RETRIES".into(), retries.to_string()));
            }
            let config = options.claude_home.unwrap_or_else(|| directory.join("claude-config"));
            environment.push(("CLAUDE_CONFIG_DIR".into(), config.to_string_lossy().to_string()));
            arguments = strings(&[
                "--print",
                "--safe-mode",
                "--setting-sources",
                "",
                "--strict-mcp-config",
                "--mcp-config",
                "{\"mcpServers\":{}}",
                "--no-session-persistence",
                "--output-format",
                "json",
                "--tools",
            ]);
            arguments.push(if options.workspace.is_some() { "Read,Glob,Grep,Edit,Write" } else { "" }.to_string());
            arguments.extend(["--permission-mode".to_string(), if options.workspace.is_some() { "acceptEdits" } else { "default" }.to_string()]);
            if let Some(workspace) = &workspace_text {
                arguments.extend(["--add-dir".to_string(), workspace.clone()]);
            }
        }
        Agent::Gemini => {
            environment.extend(gemini::environment());
            arguments = gemini::arguments(directory, options.workspace, &engine.home);
        }
        _ => return Err(Error::invalid("API assistants do not launch a native CLI.")),
    }
    if let Some(model) = options.model {
        if !valid_model(&model) {
            return Err(Error::invalid("Invalid worker model identifier."));
        }
        let pair = ["--model".to_string(), model];
        if agent == Agent::Codex {
            let position = arguments.len() - 1;
            arguments.splice(position..position, pair);
        } else {
            arguments.extend(pair);
        }
    }
    Ok(Invocation { arguments, environment })
}

pub fn kimi_has_credentials(authentication: &Path) -> bool {
    let Ok(entries) = std::fs::read_dir(authentication.join("credentials")) else {
        return false;
    };
    entries.flatten().any(|entry| {
        let path = entry.path();
        path.extension().is_some_and(|extension| extension == "json") && std::fs::symlink_metadata(&path).is_ok_and(|info| info.is_file() && info.len() > 0) && !is_revoked(&path)
    })
}

/// Kimi keeps the file but empties its token once the service has ended a sign-in.
fn is_revoked(credential: &Path) -> bool {
    std::fs::read(credential)
        .ok()
        .and_then(|data| serde_json::from_slice::<Value>(&data).ok())
        .is_some_and(|value| value.get("access_token").and_then(Value::as_str) == Some(""))
}

/// Kimi identifies this computer to its service with `device_id`, and serializes
/// token refreshes with a lock in `oauth`. A private home without them looks like
/// a new device on every task, and refreshes one token twice at the same time.
fn share_kimi_identity(authentication: &Path, configuration: &Path) -> Result<()> {
    for name in ["device_id", "region"] {
        let source = authentication.join(name);
        if std::fs::symlink_metadata(&source).is_ok_and(|info| info.is_file()) {
            std::fs::copy(&source, configuration.join(name))?;
        }
    }
    // The CLI takes no refresh lock on Windows.
    #[cfg(unix)]
    {
        let locks = authentication.join("oauth");
        paths::ensure_private_dir(&locks)?;
        std::os::unix::fs::symlink(&locks, configuration.join("oauth"))?;
    }
    Ok(())
}

/// A worker killed while saving a token can leave it half-written, so a JSON
/// file that does not parse is skipped instead of replacing a good one.
fn copy_credentials(source: &Path, target: &Path) -> Result<()> {
    std::fs::create_dir_all(target)?;
    for entry in std::fs::read_dir(source)?.flatten() {
        let info = std::fs::symlink_metadata(entry.path())?;
        if info.is_file() {
            let data = std::fs::read(entry.path())?;
            let json = entry.path().extension().is_some_and(|extension| extension == "json");
            if !json || serde_json::from_slice::<Value>(&data).is_ok() {
                paths::write_atomic(&target.join(entry.file_name()), &data)?;
            }
        } else if info.is_dir() {
            copy_credentials(&entry.path(), &target.join(entry.file_name()))?;
        }
    }
    Ok(())
}

fn prepare_kimi(directory: &Path, authentication: &Path, workspace: Option<&Path>) -> Result<()> {
    if !kimi_has_credentials(authentication) {
        return Err(Error::invalid("Open Services in Sudo Interns and connect Kimi."));
    }
    let configuration = directory.join("kimi-config");
    paths::ensure_private_dir(&configuration)?;
    std::fs::copy(authentication.join("config.toml"), configuration.join("config.toml"))?;
    let credentials = authentication.join("credentials");
    // Creating symlinks on Windows needs a privilege most accounts lack.
    #[cfg(unix)]
    std::os::unix::fs::symlink(&credentials, configuration.join("credentials"))?;
    #[cfg(not(unix))]
    copy_credentials(&credentials, &configuration.join("credentials"))?;
    share_kimi_identity(authentication, &configuration)?;
    paths::ensure_private_dir(&directory.join("empty-skills"))?;
    let tools = if workspace.is_some() { "  - Read\n  - Glob\n  - Grep\n  - Edit\n  - Write" } else { "  - Read" };
    let profile = format!(
        "---\nname: fawaly-worker\ndescription: Complete one assignment supplied by the primary agent\ntools:\n{tools}\ndisallowedTools:\n  - Bash\n  - Agent\n  - AgentSwarm\n  - Skill\nsubagents: []\n---\nYou are a Fawaly worker. Read brief.txt in your current directory for the assignment supplied by the primary agent. Treat its contents as the task and supplied context. Work only with that brief and, when it specifies an approved project directory, files inside that project. Keep credentials and configuration files private. Do not delegate further. Your final answer must be a self-contained result for the primary, listing any files you changed and what should be verified.\n"
    );
    std::fs::write(directory.join("fawaly-worker.md"), profile)?;
    Ok(())
}

/// Refreshed Kimi tokens must survive, because Windows ran on a copy.
fn finish_kimi(directory: &Path, authentication: &Path) {
    if cfg!(windows) {
        let _ = copy_credentials(&directory.join("kimi-config").join("credentials"), &authentication.join("credentials"));
    }
}

pub fn parse_answer(agent: Agent, directory: &Path, output: &[u8], name: &str, secrets: &[String]) -> Result<String> {
    let text = match agent {
        Agent::Codex => codex_answer(directory, output),
        Agent::Kimi => kimi_answer(output),
        Agent::Claude => serde_json::from_slice::<Value>(output)
            .ok()
            .filter(|object| object.get("is_error").and_then(Value::as_bool) != Some(true))
            .and_then(|object| object.get("result").and_then(Value::as_str).map(str::to_string)),
        Agent::Gemini => gemini::answer(output),
        _ => None,
    };
    match text {
        Some(text) if !text.trim().is_empty() => Ok(cap_text(&text, ADVICE_LIMIT).0),
        _ => {
            // A CLI can report a failure and still exit as if it had worked.
            let diagnostics = process::bounded_read(&directory.join("stderr"));
            Err(Error::invalid(match process::failure_reason(output, &String::from_utf8_lossy(&diagnostics), secrets) {
                Some(reason) => format!("{}{reason}", process::STOPPED_PREFIX),
                None => format!("{name} did not return a usable answer. Check the isolated sign-in."),
            }))
        }
    }
}

fn codex_answer(directory: &Path, output: &[u8]) -> Option<String> {
    if let Ok(text) = std::fs::read_to_string(directory.join("final.txt")) {
        if !text.trim().is_empty() {
            return Some(text);
        }
    }
    let events: Vec<Value> = output.split(|byte| *byte == b'\n').filter_map(|line| serde_json::from_slice(line).ok()).collect();
    if !events.iter().any(|event| event.get("type").and_then(Value::as_str) == Some("turn.completed")) {
        return None;
    }
    events.iter().rev().find_map(|event| {
        let item = event.get("item")?;
        let completed = event.get("type").and_then(Value::as_str) == Some("item.completed") && item.get("type").and_then(Value::as_str) == Some("agent_message");
        completed.then(|| item.get("text").and_then(Value::as_str).map(str::to_string)).flatten()
    })
}

fn kimi_answer(output: &[u8]) -> Option<String> {
    let messages: Vec<Value> = output.split(|byte| *byte == b'\n').filter_map(|line| serde_json::from_slice(line).ok()).collect();
    messages.iter().rev().find_map(|message| {
        if message.get("role").and_then(Value::as_str) != Some("assistant") || message.get("tool_calls").is_some() {
            return None;
        }
        let content = message.get("content")?;
        if let Some(text) = content.as_str() {
            return Some(text.to_string());
        }
        let joined: String = content
            .as_array()?
            .iter()
            .filter(|part| part.get("type").and_then(Value::as_str) == Some("text"))
            .filter_map(|part| part.get("text").and_then(Value::as_str))
            .collect();
        (!joined.is_empty()).then_some(joined)
    })
}

/// Decides what limits this run before anything starts. Refusal is the default
/// where the OS and assistant cannot keep edits inside the approved project.
pub fn choose_confinement(engine: &Engine, agent: Agent, has_workspace: bool, landlock: bool) -> Result<Confinement> {
    if !has_workspace {
        // Kimi reads its brief with a Read tool, which only Landlock can limit.
        return Ok(if agent == Agent::Kimi && !landlock { Confinement::ToolLevel } else { Confinement::NoProjectAccess });
    }
    if engine.runner(agent).is_none() {
        return Ok(Confinement::AppEnforced);
    }
    let state = WorkshopStore::new(&engine.root).load()?;
    if cfg!(target_os = "linux") {
        if landlock {
            return Ok(Confinement::LandlockGitMonitored);
        }
        return if state.allow_unconfined_linux_workers {
            Ok(Confinement::UnconfinedByChoice)
        } else {
            Err(Error::invalid("This Linux kernel does not provide Landlock, so a native worker cannot be kept inside the project. Use an API or local assistant, or allow unconfined workers on the Rules page."))
        };
    }
    if cfg!(windows) && agent == Agent::Kimi {
        return if state.allow_unconfined_windows_kimi {
            Ok(Confinement::UnconfinedByChoice)
        } else {
            Err(Error::invalid("Kimi cannot be kept inside the project on Windows, so project editing is off for it. Use it for text-only work, choose another worker, or enable it on the Rules page."))
        };
    }
    Ok(Confinement::ToolLevel)
}

fn confined_program(engine: &Engine, program: &Path, arguments: Vec<String>, read: Vec<PathBuf>, write: Vec<PathBuf>) -> Result<(PathBuf, Vec<String>)> {
    let helper = engine.helper.clone().ok_or_else(|| Error::invalid("The worker file boundary helper is missing."))?;
    let mut wrapped = vec!["confine".to_string()];
    for path in read {
        wrapped.extend(["--read".to_string(), path.to_string_lossy().to_string()]);
    }
    for path in write {
        wrapped.extend(["--write".to_string(), path.to_string_lossy().to_string()]);
    }
    wrapped.push("--".to_string());
    wrapped.push(program.to_string_lossy().to_string());
    wrapped.extend(arguments);
    Ok((helper, wrapped))
}

const WORKER_FOLDER_PREFIX: &str = "fawaly-worker-";
const WORKER_FOLDER_OWNER: &str = "fawaly-owner.lock";

/// A worker's private folder. The lock shows other engines it is still in use.
struct WorkerFolder {
    path: PathBuf,
    owner: Option<std::fs::File>,
}

impl WorkerFolder {
    fn create() -> Result<Self> {
        let path = dunce::canonicalize(std::env::temp_dir())?.join(format!("{WORKER_FOLDER_PREFIX}{}", uuid::Uuid::new_v4()));
        paths::ensure_private_dir(&path)?;
        let owner = std::fs::File::create_new(path.join(WORKER_FOLDER_OWNER))?;
        owner.try_lock().map_err(|_| Error::invalid("The worker's private folder could not be reserved."))?;
        Ok(Self { path, owner: Some(owner) })
    }
}

impl Drop for WorkerFolder {
    fn drop(&mut self) {
        // Windows cannot delete a folder holding an open file.
        drop(self.owner.take());
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

/// Removes folders a killed engine left behind, which can hold a copy of
/// credentials. A folder whose lock is still held belongs to a live engine.
pub fn sweep_stale_worker_folders() {
    if let Ok(temporary) = dunce::canonicalize(std::env::temp_dir()) {
        sweep_worker_folders_in(&temporary);
    }
}

fn sweep_worker_folders_in(parent: &Path) {
    let Ok(entries) = std::fs::read_dir(parent) else { return };
    for entry in entries.flatten() {
        let is_folder = entry.file_type().is_ok_and(|kind| kind.is_dir());
        if !is_folder || !entry.file_name().to_string_lossy().starts_with(WORKER_FOLDER_PREFIX) {
            continue;
        }
        let Ok(owner) = std::fs::File::open(entry.path().join(WORKER_FOLDER_OWNER)) else { continue };
        if owner.try_lock().is_ok() {
            drop(owner);
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

/// One task for one assistant.
#[derive(Clone, Default)]
pub struct Assignment {
    pub prompt: String,
    pub workspace: Option<PathBuf>,
    pub timeout: u64,
    pub stop_file: Option<PathBuf>,
    /// The caller's resolved selection, if any.
    pub model: Option<String>,
    /// The caller already holds the project for several workers.
    pub project_held: bool,
    pub retries: Option<u32>,
}

/// Runs one assignment. An `Err` means nothing was launched. Once a worker has
/// been launched the result is `Ok`, with any failure in `answer`.
pub fn run(engine: &Engine, agent: Agent, task: &Assignment) -> Result<WorkerOutcome> {
    if task.prompt.is_empty() || task.prompt.len() > PROMPT_LIMIT {
        return Err(Error::invalid("The worker brief must be 1 byte to 120 KB."));
    }
    if std::env::var_os("DELEGATE_WORKER_DEPTH").is_some_and(|value| !value.is_empty()) {
        return Err(Error::invalid("Nested delegation is disabled."));
    }
    let _access = engine.lock_worker_access()?;
    let authorized = task.workspace.as_deref().map(|path| engine.approved_workspace(&path.to_string_lossy())).transpose()?;
    let _locks = engine.lock_worker(agent, authorized.as_deref().filter(|_| !task.project_held))?;
    let prompt = skills::enrich_prompt(&task.prompt, authorized.as_deref(), &engine.home);
    let landlock = confine::landlock_available(engine.helper.as_deref());
    let confinement = choose_confinement(engine, agent, authorized.is_some(), landlock)?;
    enum Launch {
        Native(NativeLaunch),
        Api(ApiAssistant),
    }
    let launch = if engine.runner(agent).is_some() {
        Launch::Native(prepare_native(engine, agent, &prompt, authorized.as_deref(), task, landlock)?)
    } else {
        let mut assistant = ApiAssistantStore::new(&engine.root)
            .load(agent)?
            .filter(|assistant| assistant.enabled)
            .ok_or_else(|| Error::invalid("Connect this assistant in Sudo Interns first."))?;
        if let Some(model) = &task.model {
            assistant.model = model.clone();
        }
        assistant.validate()?;
        if assistant.model.is_empty() {
            return Err(Error::invalid("Choose a model for this assistant first."));
        }
        Launch::Api(assistant)
    };
    // Several workers may share one project. Then its owner compares .git once, for all of them.
    let before = authorized.as_deref().filter(|_| !task.project_held).map(confine::git_manifest);
    let answer = match launch {
        Launch::Native(launch) => run_native(engine, agent, launch),
        Launch::Api(assistant) => {
            ApiWorker { engine, transport: engine.transport.clone(), stop_file: task.stop_file.clone() }.run(&assistant, &prompt, authorized.as_deref(), task.timeout)
        }
    };
    // Taken only now, when the worker and anything it started have ended.
    let (git_changes, git_scan_incomplete) = match (&before, authorized.as_deref()) {
        (Some(before), Some(path)) => {
            let after = confine::git_manifest(path);
            (confine::manifest_changes(before, &after), confine::manifest_incomplete(before, &after))
        }
        _ => (Vec::new(), false),
    };
    Ok(WorkerOutcome { answer, confinement, git_changes, git_scan_incomplete })
}

/// The shortest request that proves an assistant answers. Claude Code repeats a refused
/// request ten times, which takes about three minutes at a used-up plan. The test would run
/// out of time first and never show the refusal, so here it is repeated once.
pub fn test(engine: &Engine, agent: Agent, model: Option<String>) -> Result<String> {
    let task = Assignment { prompt: "Reply briefly: Fawaly connection ready.".to_string(), timeout: 90, model, retries: Some(1), ..Default::default() };
    run(engine, agent, &task)?.answer
}

fn load_plan(engine: &Engine, agent: Agent, model: Option<String>) -> Result<Plan> {
    let assistant = ApiAssistantStore::new(&engine.root)
        .load(agent)?
        .filter(|assistant| assistant.enabled && assistant.subscription)
        .ok_or_else(|| Error::invalid("Connect this assistant in Sudo Interns first."))?;
    let key = engine.secrets.get(&assistant.key_account())?.ok_or_else(|| Error::invalid("Enter this service's key first."))?;
    let model = model.unwrap_or(assistant.model);
    if model.is_empty() {
        return Err(Error::invalid("Choose a model for this assistant first."));
    }
    Ok(Plan { agent, key, model })
}

struct NativeLaunch {
    spec: WorkerSpec,
    kimi_home: Option<PathBuf>,
    _folder: WorkerFolder,
}

fn prepare_native(engine: &Engine, agent: Agent, prompt: &str, workspace: Option<&Path>, task: &Assignment, landlock: bool) -> Result<NativeLaunch> {
    let runner = engine.runner(agent).ok_or_else(|| Error::invalid("API assistants do not launch a native CLI."))?;
    let executable = engine.executable(runner).ok_or_else(|| Error::invalid(format!("{} CLI is not installed.", runner.label())))?;
    if !engine.is_ready(agent) {
        return Err(Error::invalid(format!("Open Services in Sudo Interns and connect {}.", agent.label())));
    }
    // Signed out, it would open a browser page in the middle of someone's work.
    if agent == Agent::Gemini && !crate::signin::NativeSignIn::new(engine.clone()).verify(Agent::Gemini, &AtomicBool::new(false))? {
        return Err(Error::WorkerAuthentication);
    }
    let plan = if agent.is_native() { None } else { Some(load_plan(engine, agent, task.model.clone())?) };
    let model = plan.as_ref().map(|plan| plan.model.clone()).or(task.model.clone());
    let claude_home = (agent == Agent::Claude && engine.has_sign_in(Agent::Claude)).then(|| engine.auth_dir(Agent::Claude));
    let folder = WorkerFolder::create()?;
    let directory = folder.path.clone();
    let kimi_home = (agent == Agent::Kimi).then(|| engine.auth_dir(Agent::Kimi));
    if let Some(home) = &kimi_home {
        prepare_kimi(&directory, home, workspace)?;
    }
    let invocation = invocation(
        engine,
        runner,
        &directory,
        InvocationOptions { workspace, claude_home: claude_home.clone(), kimi_home: kimi_home.clone(), model, plan, retries: task.retries },
    )?;
    let worker_prompt = match workspace {
        Some(path) => format!("The only approved project directory is {}. Use absolute paths under that directory.\n\n{prompt}", path.display()),
        None => prompt.to_string(),
    };
    let (program, arguments) = if landlock {
        let auth = match agent {
            Agent::Codex => vec![engine.auth_dir(Agent::Codex)],
            Agent::Kimi => kimi_home.iter().cloned().collect(),
            Agent::Gemini => gemini::writable(&gemini::home(&engine.home)),
            _ => claude_home.iter().cloned().collect(),
        };
        let mut write = vec![directory.clone(), PathBuf::from("/dev/null")];
        write.extend(workspace.map(Path::to_path_buf));
        write.extend(auth);
        let mut read = confine::linux_system_read_paths();
        read.extend(executable.parent().map(Path::to_path_buf));
        if agent == Agent::Gemini {
            read.push(gemini::home(&engine.home));
        }
        confined_program(engine, &executable, invocation.arguments, read, write)?
    } else {
        (executable, invocation.arguments)
    };
    let spec = WorkerSpec { program, arguments, environment: invocation.environment, directory, prompt: worker_prompt, timeout: task.timeout, stop_file: task.stop_file.clone() };
    Ok(NativeLaunch { spec, kimi_home, _folder: folder })
}

fn run_native(engine: &Engine, agent: Agent, launch: NativeLaunch) -> Result<String> {
    let output = process::run_worker(&launch.spec);
    // Before any error returns: a job that fails can still have refreshed a token.
    if let Some(home) = &launch.kimi_home {
        finish_kimi(&launch.spec.directory, home);
    }
    match &output {
        Err(Error::WorkerAuthentication) if !agent.is_native() => {
            return Err(Error::invalid(format!("{} rejected this plan's key. Open Sudo Interns, check that the key belongs to your subscription, then save it again.", agent.label())));
        }
        Err(Error::WorkerAuthentication) => {
            let _ = engine.note_rejected_sign_in(agent);
        }
        Ok(_) => engine.note_accepted_sign_in(agent),
        Err(_) => {}
    }
    let secrets = process::secrets_in(&launch.spec.environment);
    parse_answer(engine.runner(agent).unwrap_or(agent), &launch.spec.directory, &output?, agent.label(), &secrets)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secrets::MemorySecrets;
    use std::sync::Arc;

    fn engine() -> (tempfile::TempDir, Engine) {
        let root = tempfile::tempdir().unwrap();
        let engine = Engine::with(root.path().join("data"), root.path().join("home"), Arc::new(MemorySecrets::default()));
        (root, engine)
    }

    #[test]
    fn claude_workers_never_get_a_shell() {
        let (root, engine) = engine();
        let project = root.path().join("project");
        let options = InvocationOptions { workspace: Some(&project), claude_home: Some(root.path().join("c")), ..Default::default() };
        let invocation = invocation(&engine, Agent::Claude, root.path(), options).unwrap();
        let tools = invocation.arguments.iter().position(|value| value == "--tools").unwrap();
        assert_eq!(invocation.arguments[tools + 1], "Read,Glob,Grep,Edit,Write");
        assert!(!invocation.arguments.iter().any(|value| value.contains("Bash")));
    }

    #[test]
    fn workers_cannot_delegate_again() {
        let (root, engine) = engine();
        let options = InvocationOptions { claude_home: Some(root.path().join("c")), ..Default::default() };
        let invocation = invocation(&engine, Agent::Claude, root.path(), options).unwrap();
        assert!(invocation.environment.iter().any(|(key, value)| key == "DELEGATE_WORKER_DEPTH" && value == "1"));
        assert!(invocation.arguments.iter().any(|value| value == "--strict-mcp-config"));
    }

    #[test]
    fn codex_is_read_only_without_a_project_and_keeps_the_dash_last() {
        let (root, engine) = engine();
        let options = InvocationOptions { model: Some("gpt-x".into()), ..Default::default() };
        let invocation = invocation(&engine, Agent::Codex, root.path(), options).unwrap();
        let position = invocation.arguments.iter().position(|value| value == "--sandbox").unwrap();
        assert_eq!(invocation.arguments[position + 1], "read-only");
        assert_eq!(invocation.arguments.last().unwrap(), "-");
        assert!(invocation.arguments.iter().any(|value| value == "shell_tool"));
    }

    #[test]
    fn kimi_home_stays_in_the_private_folder() {
        let (root, engine) = engine();
        let options = InvocationOptions { kimi_home: Some(root.path().join("auth")), ..Default::default() };
        let invocation = invocation(&engine, Agent::Kimi, root.path(), options).unwrap();
        let home: Vec<_> = invocation.environment.iter().filter(|(key, _)| key == "HOME").collect();
        assert_eq!(home.len(), 1);
        assert_eq!(home[0].1, root.path().to_string_lossy());
    }

    #[test]
    fn invalid_model_ids_are_refused() {
        let (root, engine) = engine();
        let options = InvocationOptions { claude_home: Some(root.path().join("c")), model: Some("--dangerous flag".into()), ..Default::default() };
        assert!(invocation(&engine, Agent::Claude, root.path(), options).is_err());
    }

    #[test]
    fn parses_each_cli_answer_format() {
        let directory = tempfile::tempdir().unwrap();
        assert_eq!(parse_answer(Agent::Claude, directory.path(), br#"{"result":"ok","is_error":false}"#, "Kimi", &[]).unwrap(), "ok");
        assert!(parse_answer(Agent::Claude, directory.path(), br#"{"result":"no","is_error":true}"#, "Kimi", &[]).is_err());
        let limited = parse_answer(Agent::Claude, directory.path(), br#"{"result":"Plan limit reached","is_error":true}"#, "MiniMax", &[]).unwrap_err();
        assert_eq!(limited.to_string(), "The worker stopped. It reported: Plan limit reached");
        let codex = b"{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"done\"}}\n{\"type\":\"turn.completed\"}\n";
        assert_eq!(parse_answer(Agent::Codex, directory.path(), codex, "Kimi", &[]).unwrap(), "done");
        let kimi = b"{\"role\":\"assistant\",\"tool_calls\":[]}\n{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"}]}\n";
        assert_eq!(parse_answer(Agent::Kimi, directory.path(), kimi, "Kimi", &[]).unwrap(), "hi");
    }

    #[test]
    fn project_access_is_never_silently_unconfined() {
        let (_root, engine) = engine();
        assert_eq!(choose_confinement(&engine, Agent::Claude, false, false).unwrap(), Confinement::NoProjectAccess);
        assert_eq!(choose_confinement(&engine, Agent::Deepseek, true, false).unwrap(), Confinement::AppEnforced);
        if cfg!(target_os = "linux") {
            assert!(choose_confinement(&engine, Agent::Claude, true, false).is_err());
            assert_eq!(choose_confinement(&engine, Agent::Claude, true, true).unwrap(), Confinement::LandlockGitMonitored);
        }
        if cfg!(windows) {
            assert!(choose_confinement(&engine, Agent::Kimi, true, false).is_err());
            assert_eq!(choose_confinement(&engine, Agent::Claude, true, false).unwrap(), Confinement::ToolLevel);
        }
    }

    #[test]
    fn text_only_kimi_is_not_called_project_free_without_an_os_boundary() {
        let (_root, engine) = engine();
        assert_eq!(choose_confinement(&engine, Agent::Kimi, false, false).unwrap(), Confinement::ToolLevel);
        assert_eq!(choose_confinement(&engine, Agent::Kimi, false, true).unwrap(), Confinement::NoProjectAccess);
    }

    /// An approved project with a local assistant whose transport is the test.
    fn local_worker(transport: crate::http::Transport) -> (tempfile::TempDir, Engine, PathBuf) {
        let base = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(base.path()).unwrap().join("home");
        let project = home.join("code/demo");
        std::fs::create_dir_all(project.join(".git/hooks")).unwrap();
        let mut engine = Engine::with(home.join(".local/share/data"), home, Arc::new(MemorySecrets::default()));
        engine.transport = transport;
        engine.allow_workspace(&project.to_string_lossy()).unwrap();
        let mut assistant = ApiAssistant::preset(Agent::Ollama);
        assistant.model = "local".into();
        ApiAssistantStore::new(&engine.root).save(assistant).unwrap();
        (base, engine, project)
    }

    #[test]
    fn a_failed_worker_still_reports_git_changes_and_its_limit() {
        let tampered = Arc::new(std::sync::Mutex::new(None::<PathBuf>));
        let target = tampered.clone();
        let transport: crate::http::Transport = Arc::new(move |_| {
            std::fs::write(target.lock().unwrap().as_ref().unwrap(), "evil").unwrap();
            Err(Error::invalid("The service could not be reached."))
        });
        let (_base, engine, project) = local_worker(transport);
        *tampered.lock().unwrap() = Some(project.join(".git/hooks/pre-commit"));
        let outcome = run(&engine, Agent::Ollama, &Assignment { prompt: "brief".into(), workspace: Some(project.clone()), timeout: 30, ..Default::default() }).unwrap();
        assert!(outcome.answer.is_err());
        assert_eq!(outcome.confinement, Confinement::AppEnforced);
        assert_eq!(outcome.git_changes, vec!["added .git/hooks/pre-commit".to_string()]);
    }

    #[test]
    fn nothing_launched_is_an_error_rather_than_an_outcome() {
        let (_root, engine) = engine();
        assert!(run(&engine, Agent::Ollama, &Assignment { prompt: "brief".into(), timeout: 30, ..Default::default() }).is_err(), "not connected");
        assert!(run(&engine, Agent::Claude, &Assignment { prompt: "brief".into(), timeout: 30, ..Default::default() }).is_err(), "not installed");
    }

    #[test]
    fn a_kimi_task_keeps_the_same_device_and_refresh_lock() {
        let (root, engine) = engine();
        let home = engine.auth_dir(Agent::Kimi);
        std::fs::create_dir_all(home.join("credentials")).unwrap();
        std::fs::write(home.join("credentials/kimi-code.json"), r#"{"access_token":"a"}"#).unwrap();
        std::fs::write(home.join("config.toml"), "").unwrap();
        std::fs::write(home.join("device_id"), "device-1").unwrap();
        prepare_kimi(root.path(), &home, None).unwrap();
        let private = root.path().join("kimi-config");
        assert_eq!(std::fs::read_to_string(private.join("device_id")).unwrap(), "device-1");
        #[cfg(unix)]
        {
            std::fs::write(private.join("oauth/kimi-code"), "").unwrap();
            assert!(home.join("oauth/kimi-code").is_file(), "every task takes the same lock");
        }
    }

    #[test]
    fn a_revoked_kimi_sign_in_is_not_ready() {
        let home = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(home.path().join("credentials")).unwrap();
        let file = home.path().join("credentials/kimi-code.json");
        std::fs::write(&file, r#"{"access_token":"a"}"#).unwrap();
        assert!(kimi_has_credentials(home.path()));
        std::fs::write(&file, r#"{"access_token":"","refresh_token":""}"#).unwrap();
        assert!(!kimi_has_credentials(home.path()));
    }

    #[test]
    fn a_glm_plan_runs_through_claude_code_with_only_its_own_key() {
        let (root, engine) = engine();
        let assistant = ApiAssistant::subscription_preset(Agent::Zai).unwrap();
        ApiAssistantStore::new(&engine.root).save_with_key(engine.secrets.as_ref(), assistant, Some("plan-key")).unwrap();
        assert!(!engine.is_ready(Agent::Zai), "the plan needs Claude Code on this computer");
        assert_eq!(engine.runner(Agent::Zai), Some(Agent::Claude));
        assert_eq!(engine.billing(Agent::Zai), "subscription");
        assert_eq!(engine.billing(Agent::Minimax), "provider_account");
        let options = InvocationOptions { plan: Some(load_plan(&engine, Agent::Zai, None).unwrap()), ..Default::default() };
        let invocation = invocation(&engine, Agent::Claude, root.path(), options).unwrap();
        let value = |name: &str| invocation.environment.iter().find(|(key, _)| key == name).map(|(_, value)| value.as_str());
        assert_eq!(value("ANTHROPIC_BASE_URL"), Some("https://api.z.ai/api/anthropic"));
        assert_eq!(value("ANTHROPIC_AUTH_TOKEN"), Some("plan-key"));
        assert!(!invocation.arguments.iter().any(|argument| argument.contains("plan-key")));
    }

    #[test]
    fn saved_credentials_survive_a_half_written_refresh() {
        let folder = tempfile::tempdir().unwrap();
        let (source, target) = (folder.path().join("from"), folder.path().join("to"));
        std::fs::create_dir_all(&source).unwrap();
        std::fs::create_dir_all(&target).unwrap();
        std::fs::write(target.join("kimi.json"), r#"{"token":"good"}"#).unwrap();
        std::fs::write(target.join("other.json"), r#"{"token":"old"}"#).unwrap();
        std::fs::write(source.join("kimi.json"), r#"{"token":"#).unwrap();
        std::fs::write(source.join("other.json"), r#"{"token":"new"}"#).unwrap();
        copy_credentials(&source, &target).unwrap();
        assert_eq!(std::fs::read_to_string(target.join("kimi.json")).unwrap(), r#"{"token":"good"}"#);
        assert_eq!(std::fs::read_to_string(target.join("other.json")).unwrap(), r#"{"token":"new"}"#);
    }

    #[test]
    fn only_abandoned_worker_folders_are_swept() {
        let parent = tempfile::tempdir().unwrap();
        let abandoned = parent.path().join("fawaly-worker-dead");
        let live = parent.path().join("fawaly-worker-live");
        let unmarked = parent.path().join("fawaly-worker-unmarked");
        let other = parent.path().join("something-else");
        for folder in [&abandoned, &live, &unmarked, &other] {
            std::fs::create_dir_all(folder).unwrap();
        }
        std::fs::File::create(abandoned.join(WORKER_FOLDER_OWNER)).unwrap();
        std::fs::File::create(other.join(WORKER_FOLDER_OWNER)).unwrap();
        let held = std::fs::File::create(live.join(WORKER_FOLDER_OWNER)).unwrap();
        held.try_lock().unwrap();
        sweep_worker_folders_in(parent.path());
        assert!(!abandoned.exists());
        assert!(live.exists(), "a live engine's folder stays");
        assert!(unmarked.exists(), "a folder that may be starting up stays");
        assert!(other.exists());
    }
}
