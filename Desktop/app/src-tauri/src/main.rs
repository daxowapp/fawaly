#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use fawaly_core::api_worker::ApiWorker;
use fawaly_core::client_link::{self, Access, ClientLink, LinkState, ENGINE_NAME};
use fawaly_core::daily::{self, DailyStore};
use fawaly_core::log::ApiUsage;
use fawaly_core::model::*;
use fawaly_core::plan_limits::PlanLimits;
use fawaly_core::signin::NativeSignIn;
use fawaly_core::skills::{self, InstallPlan, ProjectSkills, Scope};
use fawaly_core::store::{apply_team, commit_team as commit_team_edit, load_daily, remove_app_data, restore_team_link, shown_reading, ApiAssistant, ApiAssistantStore, TeamLinkMarker, WorkshopStore};
use fawaly_core::updates::Updates;
use fawaly_core::{health, installer, native, official_models, openrouter, paths, secrets, support, Engine};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{Emitter, Manager, State};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;

mod work;

struct App {
    engine: Engine,
    cancel: Arc<AtomicBool>,
    plans: Mutex<HashMap<String, (InstallPlan, ProjectSkills)>>,
    /// An OpenRouter key from browser sign-in, held until the user saves it.
    pending_openrouter: Mutex<Option<String>>,
    /// What the providers last said about their plans, and when each was asked.
    limits: Mutex<HashMap<Agent, (chrono::DateTime<chrono::Utc>, Option<PlanLimits>)>>,
}

type Reply<T> = std::result::Result<T, String>;

fn text<E: ToString>(error: E) -> String {
    error.to_string()
}

fn parse_agent(value: &str) -> Reply<Agent> {
    Agent::from_provider(value).ok_or_else(|| "Unknown assistant.".to_string())
}

fn link(app: &App) -> ClientLink {
    ClientLink::new(app.engine.clone())
}

fn load_state(app: &App) -> Reply<WorkshopState> {
    WorkshopStore::new(&app.engine.root).load().map_err(text)
}

fn update_state(app: &App, change: impl FnOnce(&mut WorkshopState) -> Reply<()>) -> Reply<WorkshopState> {
    let store = WorkshopStore::new(&app.engine.root);
    let mut state = store.load().map_err(text)?;
    change(&mut state)?;
    store.save(&state).map_err(text)?;
    Ok(state)
}

fn engine_source() -> Reply<PathBuf> {
    let current = std::env::current_exe().map_err(text)?;
    let folder = current.parent().ok_or("The application folder could not be located.")?;
    let name = paths::exe_name(ENGINE_NAME);
    let candidates = [folder.join(&name), folder.join("..").join("lib").join("sudo-interns").join(&name), folder.join("resources").join(&name)];
    candidates.into_iter().find(|path| path.is_file()).ok_or_else(|| "The team engine is missing from this installation. Reinstall Sudo Interns.".to_string())
}

fn services(app: &App, state: &WorkshopState) -> Reply<Vec<Value>> {
    let store = ApiAssistantStore::new(&app.engine.root);
    let usage = ApiUsage::new(&app.engine.root);
    let limits = app.limits.lock().unwrap().clone();
    Agent::ALL
        .iter()
        .map(|agent| {
            let profile = if agent.is_native() { None } else { store.load(*agent).map_err(text)? };
            let preset = (!agent.is_native()).then(|| ApiAssistant::preset(*agent));
            let shown = profile.as_ref().or(preset.as_ref());
            let totals = if agent.is_native() { None } else { usage.totals(*agent).ok() };
            Ok(json!({
                "agent": agent.raw(),
                "label": agent.label(),
                "native": agent.is_native(),
                "primaryCapable": agent.is_primary(),
                "billing": app.engine.billing(*agent),
                "subscription": app.engine.billing(*agent) == "subscription",
                "planAvailable": ApiAssistant::plan(*agent).is_some(),
                "planModel": ApiAssistant::plan(*agent).map(|(_, model)| model),
                "planEndpoint": ApiAssistant::subscription_preset(*agent).map(|value| value.endpoint),
                "planModels": ApiAssistant::plan_models(*agent),
                "meteredModel": preset.as_ref().map(|value| value.model.clone()),
                "meteredEndpoint": preset.as_ref().map(|value| value.endpoint.clone()),
                "installed": app.engine.executable(*agent).is_some(),
                "ready": app.engine.is_ready(*agent),
                "working": app.engine.is_working(*agent),
                "setAside": app.engine.is_set_aside(*agent, state),
                "waitsForPaid": app.engine.waits_for_paid_approval(*agent, state),
                "configured": profile.is_some(),
                "enabled": profile.as_ref().is_none_or(|value| value.enabled),
                "local": preset.as_ref().is_some_and(ApiAssistant::is_local),
                "endpoint": shown.map(|value| value.endpoint.clone()),
                "model": state.worker_models.get(agent.raw()).cloned().or(shown.map(|value| value.model.clone())),
                "savedModel": profile.as_ref().map(|value| value.model.clone()),
                "dailyRequestLimit": shown.map(|value| value.daily_request_limit),
                "maxRounds": shown.map(|value| value.max_rounds),
                "replyLimit": shown.map(ApiAssistant::reply_limit),
                "usage": totals,
                "cooldown": app.engine.cooldown(*agent),
                "readsLimits": PlanLimits::READABLE.contains(agent),
                "limits": limits.get(agent).and_then(|(_, read)| read.as_ref()).map(|read| read.current(chrono::Utc::now())),
            }))
        })
        .collect()
}

/// The programs that can lead the team. `present` lets a first setup start with one the user has.
fn leads(app: &App) -> Vec<Value> {
    let link = link(app);
    let lead = |agent: &Agent| {
        json!({
            "agent": agent.raw(),
            "label": agent.label(),
            "present": link.is_present(*agent),
            "enforced": agent.takes_delegation_rules(),
            "asksAboutEdits": agent.asks_about_edits(),
            "leadOnly": agent.is_lead_only(),
        })
    };
    Agent::PRIMARY.iter().map(lead).collect()
}

#[tauri::command(async)]
fn bootstrap(app: State<'_, App>) -> Reply<Value> {
    let state = load_state(&app)?;
    Ok(json!({
        "services": services(&app, &state)?,
        "leads": leads(&app),
        "paidWorkersAllowed": state.paid_workers_allowed(),
        "platform": {"os": std::env::consts::OS, "arch": std::env::consts::ARCH},
        "capabilities": support::capabilities(&app.engine),
        "workspaces": app.engine.workspaces().map_err(text)?,
        "firstTaskFolder": fawaly_core::first_task::folder(&app.engine),
        "updates": Updates::new(&app.engine.root).state(),
        "version": fawaly_core::VERSION,
        "selftest": std::env::var_os(SELFTEST_FILE).is_some(),
        "state": state,
    }))
}

/// Only the services, which change while tasks run.
#[tauri::command(async)]
fn list_services(app: State<'_, App>) -> Reply<Vec<Value>> {
    services(&app, &load_state(&app)?)
}

/// Packaging tests set this to confirm the page really rendered in the system
/// WebView. Nothing is written unless the variable is present.
const SELFTEST_FILE: &str = "SUDO_INTERNS_UI_SELFTEST";

#[tauri::command(async)]
fn selftest_report(text: String, dir: String) -> Reply<()> {
    use std::io::Write;
    let Some(path) = std::env::var_os(SELFTEST_FILE) else {
        return Ok(());
    };
    let mut file = std::fs::OpenOptions::new().create(true).append(true).open(path).map_err(self::text)?;
    writeln!(file, "{}", json!({"dir": dir, "text": text})).map_err(self::text)
}

#[tauri::command(async)]
fn set_preferences(app: State<'_, App>, arabic: Option<bool>, appearance: Option<Appearance>) -> Reply<()> {
    update_state(&app, |state| {
        if let Some(arabic) = arabic {
            state.arabic = arabic;
        }
        if let Some(appearance) = appearance {
            state.appearance = appearance;
        }
        Ok(())
    })?;
    Ok(())
}

/// Each control on the rules page saves by itself, so only what changed is sent.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RulesInput {
    mode: Option<AdvisorMode>,
    max_rounds: Option<u32>,
    timeout_minutes: Option<u64>,
    timeout_seconds: Option<u64>,
    /// The order for one kind of work. An empty one goes back to the team's own order.
    order: Option<(String, Vec<Agent>)>,
    one_at_a_time: Option<bool>,
    allow_paid_workers: Option<bool>,
    allow_direct_edits: Option<bool>,
    uses_desktop_primary: Option<bool>,
    allow_unconfined_windows_kimi: Option<bool>,
    allow_unconfined_linux_workers: Option<bool>,
}

#[tauri::command(async)]
fn save_team(app: State<'_, App>, team: TeamSettings, mode: AdvisorMode) -> Reply<()> {
    team.validate().map_err(text)?;
    update_state(&app, |state| {
        apply_team(state, team, mode);
        Ok(())
    })?;
    Ok(())
}

/// Checks an edit in progress. An existing team changes only in `commit_team`.
#[tauri::command(async)]
fn check_team(team: TeamSettings) -> Reply<()> {
    team.validate().map_err(text)
}

/// Returns a previous primary that could not be disconnected, for the page to report.
#[tauri::command(async)]
fn commit_team(app: State<'_, App>, team: TeamSettings, mode: AdvisorMode) -> Reply<Option<Agent>> {
    commit_team_edit(&link(&app), &engine_source()?, team, mode).map_err(text)
}

#[tauri::command(async)]
fn save_rules(app: State<'_, App>, rules: RulesInput) -> Reply<()> {
    if rules.max_rounds.is_some_and(|value| !(1..=5).contains(&value)) || rules.timeout_minutes.is_some_and(|value| !(1..=10).contains(&value)) {
        return Err("Choose 1 to 5 rounds and 1 to 10 minutes.".to_string());
    }
    update_state(&app, |state| {
        let mut policy = state.delegation_policy.clone().unwrap_or_default();
        policy.timeout_seconds = rules.timeout_seconds.unwrap_or(policy.timeout_seconds);
        policy.one_at_a_time = rules.one_at_a_time.unwrap_or(policy.one_at_a_time);
        if let Some((kind, order)) = rules.order {
            if order.is_empty() {
                policy.orders.remove(&kind);
            } else {
                policy.orders.insert(kind, order);
            }
        }
        policy.validate(state.team.as_ref()).map_err(text)?;
        state.delegation_policy = Some(policy);
        state.advisors.mode = rules.mode.unwrap_or(state.advisors.mode);
        state.advisors.max_rounds = rules.max_rounds.unwrap_or(state.advisors.max_rounds);
        state.advisors.timeout_minutes = rules.timeout_minutes.unwrap_or(state.advisors.timeout_minutes);
        state.allow_paid_workers = rules.allow_paid_workers.or(state.allow_paid_workers);
        state.allow_direct_edits = rules.allow_direct_edits.unwrap_or(state.allow_direct_edits);
        state.uses_desktop_primary = rules.uses_desktop_primary.unwrap_or(state.uses_desktop_primary);
        state.allow_unconfined_windows_kimi = rules.allow_unconfined_windows_kimi.unwrap_or(state.allow_unconfined_windows_kimi);
        state.allow_unconfined_linux_workers = rules.allow_unconfined_linux_workers.unwrap_or(state.allow_unconfined_linux_workers);
        Ok(())
    })?;
    Ok(())
}

/// Gives a role to somebody, or takes it back. The primary changes only in `commit_team`,
/// which also connects it.
#[tauri::command(async)]
fn set_role(app: State<'_, App>, agent: String, role: Role, on: bool) -> Reply<()> {
    let agent = parse_agent(&agent)?;
    update_state(&app, |state| {
        let before = state.team.clone().ok_or("Choose your team first.")?;
        let mut team = before.clone();
        if on {
            team.assign(agent, role);
        } else {
            team.remove(agent, role);
        }
        team.validate().map_err(text)?;
        let mode = match (before.advisor, team.advisor) {
            (_, None) => AdvisorMode::Off,
            (None, Some(_)) if state.advisors.mode == AdvisorMode::Off => AdvisorMode::Important,
            _ => state.advisors.mode,
        };
        apply_team(state, team, mode);
        Ok(())
    })?;
    Ok(())
}

#[tauri::command(async)]
fn move_worker(app: State<'_, App>, agent: String, earlier: bool) -> Reply<()> {
    let agent = parse_agent(&agent)?;
    update_state(&app, |state| {
        let mut team = state.team.clone().ok_or("Choose your team first.")?;
        let mut policy = state.delegation_policy.clone().unwrap_or_default();
        policy.move_worker(&mut team, agent, earlier);
        state.delegation_policy = Some(policy);
        state.team = Some(team);
        Ok(())
    })?;
    Ok(())
}

#[tauri::command(async)]
fn finish_onboarding(app: State<'_, App>) -> Reply<()> {
    update_state(&app, |state| {
        state.onboarding_version = Some(1);
        Ok(())
    })?;
    Ok(())
}

#[tauri::command(async)]
fn cancel_operation(app: State<'_, App>) {
    app.cancel.store(true, Ordering::SeqCst);
}

/// Installs what an assistant runs on and says whether it is signed in. A plan
/// runs on Claude Code and signs in with its key, so only the tool is prepared.
#[tauri::command(async)]
fn prepare_service(app: State<'_, App>, agent: String) -> Reply<Value> {
    let agent = parse_agent(&agent)?;
    app.cancel.store(false, Ordering::SeqCst);
    let Some(tool) = app.engine.runner(agent) else {
        return Ok(json!({"connected": app.engine.is_ready(agent)}));
    };
    if !installer::works(&app.engine, tool) {
        installer::install(&app.engine, tool, &app.cancel).map_err(text)?;
    }
    if !agent.is_native() {
        return Ok(json!({"connected": app.engine.is_ready(agent)}));
    }
    // The service being installed is what matters here. A sign-in that could not
    // be checked is shown as not connected, with the reason.
    Ok(match NativeSignIn::new(app.engine.clone()).verify(agent, &app.cancel) {
        Ok(connected) => json!({"connected": connected}),
        Err(error) => json!({"connected": false, "message": error.to_string()}),
    })
}

#[tauri::command(async)]
fn team_health(app: State<'_, App>) -> Reply<Vec<health::Issue>> {
    health::check(&link(&app)).map_err(text)
}

/// `tools_only` is the unattended repair at launch. It installs what the team runs
/// on and never edits the settings of the user's own agent.
#[tauri::command(async)]
fn repair_team(window: tauri::Window, app: State<'_, App>, tools_only: bool) -> Reply<health::Repair> {
    app.cancel.store(false, Ordering::SeqCst);
    let link = link(&app);
    health::repair(&link, &engine_source()?, tools_only, &app.cancel, &|issue| {
        let _ = window.emit("repair-step", issue);
    })
    .map_err(text)
}

#[tauri::command(async)]
fn sign_in(window: tauri::Window, app: State<'_, App>, agent: String, region: Option<String>) -> Reply<()> {
    let agent = parse_agent(&agent)?;
    app.cancel.store(false, Ordering::SeqCst);
    let notify = window.clone();
    NativeSignIn::new(app.engine.clone())
        .sign_in(agent, region.as_deref().unwrap_or("global"), &app.cancel, &move |url| {
            let _ = notify.emit("signin-url", url);
        })
        .map_err(text)?;
    app.engine.forget_cooldown(agent);
    Ok(())
}

/// The user's own command, not the copy this app keeps for its workers.
#[tauri::command(async)]
fn sign_in_primary(window: tauri::Window, app: State<'_, App>) -> Reply<()> {
    let team = load_state(&app)?.team.ok_or("Choose your team first.")?;
    app.cancel.store(false, Ordering::SeqCst);
    link(&app)
        .sign_in(team.primary, &app.cancel, &move |url| {
            let _ = window.emit("signin-url", url);
        })
        .map_err(text)
}

#[tauri::command(async)]
fn sign_out(app: State<'_, App>, agent: String) -> Reply<()> {
    let agent = parse_agent(&agent)?;
    app.cancel.store(false, Ordering::SeqCst);
    NativeSignIn::new(app.engine.clone()).sign_out(agent, &app.cancel).map_err(text)
}

#[tauri::command(async)]
fn connect_team(app: State<'_, App>) -> Reply<()> {
    let state = load_state(&app)?;
    let team = state.team.ok_or("Choose your team first.")?;
    team.validate().map_err(text)?;
    link(&app).connect(team.primary, &engine_source()?).map_err(text)?;
    // Only an upgrade reads this, and the connection above already succeeded.
    let _ = TeamLinkMarker::new(&app.engine.root).set();
    Ok(())
}

#[tauri::command(async)]
fn connection_status(app: State<'_, App>) -> Reply<Value> {
    let Some(team) = load_state(&app)?.team else {
        return Ok(json!({"state": "missing"}));
    };
    let link = link(&app);
    let state = match link.state(team.primary) {
        LinkState::Connected => "connected",
        LinkState::Missing => "missing",
        LinkState::ConnectedElsewhere => "elsewhere",
        LinkState::Unreadable => "unreadable",
    };
    Ok(json!({"state": state, "primary": team.primary, "enforces": link.enforces(team.primary), "seen": client_link::ClientSeen::load(&app.engine, team.primary)}))
}

/// Whether the user can open the program that leads the team, and is signed in to it.
#[tauri::command(async)]
fn primary_access(app: State<'_, App>, agent: String) -> Reply<&'static str> {
    let agent = Agent::from_raw(&agent).filter(|agent| agent.is_primary()).ok_or("Unknown assistant.")?;
    Ok(match link(&app).access(agent) {
        Access::Ready => "ready",
        Access::SignedOut => "signed_out",
        Access::Missing => "missing",
    })
}

#[tauri::command(async)]
fn tool_guide(app: State<'_, App>) -> client_link::ToolGuide {
    client_link::ToolGuide::new(&app.engine)
}

#[tauri::command(async)]
fn disconnect_team(app: State<'_, App>) -> Reply<bool> {
    let state = load_state(&app)?;
    let team = state.team.ok_or("Choose your team first.")?;
    let removed = link(&app).disconnect(team.primary).map_err(text)?;
    TeamLinkMarker::new(&app.engine.root).clear().map_err(text)?;
    Ok(removed)
}

#[tauri::command(async)]
fn choose_project(window: tauri::Window, app: State<'_, App>) -> Reply<Option<String>> {
    let Some(folder) = window.dialog().file().blocking_pick_folder() else {
        return Ok(None);
    };
    let path = folder.into_path().map_err(text)?;
    let approved = app.engine.allow_workspace(&path.to_string_lossy()).map_err(text)?;
    update_state(&app, |state| {
        state.project_directory = Some(approved.clone());
        Ok(())
    })?;
    Ok(Some(approved.to_string_lossy().to_string()))
}

#[tauri::command(async)]
fn pick_folder(window: tauri::Window) -> Reply<Option<String>> {
    let Some(folder) = window.dialog().file().blocking_pick_folder() else {
        return Ok(None);
    };
    Ok(Some(folder.into_path().map_err(text)?.to_string_lossy().to_string()))
}

#[tauri::command(async)]
fn revoke_project(app: State<'_, App>, path: String) -> Reply<()> {
    app.engine.deny_workspace(&path).map_err(text)?;
    update_state(&app, |state| {
        if state.project_directory.as_ref().is_some_and(|known| known.to_string_lossy() == path) {
            state.project_directory = None;
        }
        Ok(())
    })?;
    Ok(())
}

fn official_link(value: &str) -> bool {
    const HOSTS: [&str; 41] = [
        "github.com", "openrouter.ai", "platform.openai.com", "chatgpt.com", "auth.openai.com", "claude.ai", "claude.com", "console.anthropic.com", "platform.claude.com", "code.claude.com",
        "www.kimi.com", "www.kimi.ai", "kimi.com", "kimi.ai", "auth.kimi.com", "auth.kimi.ai", "z.ai", "docs.z.ai", "platform.minimax.io", "platform.deepseek.com",
        "nagdy.me", "openai.com", "www.openai.com", "developers.openai.com", "github.blog", "huggingface.co", "antigravity.google", "accounts.google.com", "one.google.com", "aistudio.google.com", "ai.google.dev",
        "cursor.com", "code.visualstudio.com", "devin.ai", "windsurf.com", "zed.dev", "ollama.com", "lmstudio.ai", "daxow.com", "www.daxow.com", "modelcontextprotocol.io",
    ];
    url::Url::parse(value).is_ok_and(|url| url.scheme() == "https" && url.host_str().is_some_and(|host| HOSTS.contains(&host)))
}

#[tauri::command(async)]
fn open_link(window: tauri::Window, url: String) -> Reply<()> {
    if !official_link(&url) {
        return Err("This link is not on the official list.".to_string());
    }
    window.opener().open_url(url, None::<&str>).map_err(text)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AssistantInput {
    agent: String,
    model: String,
    endpoint: Option<String>,
    key: Option<String>,
    use_pending_openrouter: Option<bool>,
    daily_request_limit: Option<u32>,
    max_rounds: Option<u32>,
    max_output_tokens: Option<u32>,
    enabled: Option<bool>,
    subscription: Option<bool>,
}

#[tauri::command(async)]
fn save_assistant(app: State<'_, App>, input: AssistantInput) -> Reply<()> {
    let agent = parse_agent(&input.agent)?;
    if agent.is_native() {
        return Err("Connect this service from its sign-in button.".to_string());
    }
    let store = ApiAssistantStore::new(&app.engine.root);
    let saved = store.load(agent).map_err(text)?;
    let billed = saved.as_ref().map(|saved| saved.subscription);
    let mut assistant = saved.unwrap_or_else(|| ApiAssistant::preset(agent));
    if let Some(subscription) = input.subscription {
        assistant = assistant.billed_by_plan(subscription).map_err(text)?;
    }
    if let Some(endpoint) = input.endpoint.filter(|value| !value.trim().is_empty()) {
        assistant.endpoint = endpoint.trim().to_string();
    }
    assistant.model = input.model.trim().to_string();
    if !valid_model(&assistant.model) {
        return Err("Choose a model first.".to_string());
    }
    if let Some(limit) = input.daily_request_limit {
        assistant.daily_request_limit = limit;
    }
    if let Some(rounds) = input.max_rounds {
        assistant.max_rounds = rounds;
    }
    if input.max_output_tokens.is_some() {
        assistant.max_output_tokens = input.max_output_tokens;
    }
    if let Some(enabled) = input.enabled {
        assistant.enabled = enabled;
    }
    // The sign-in key stays held until it is safely stored, so a locked keyring can be retried.
    let pending = input.use_pending_openrouter.unwrap_or(false).then(|| app.pending_openrouter.lock().unwrap().clone()).flatten();
    let key = pending.clone().or(input.key.filter(|value| !value.is_empty()));
    let subscription = assistant.subscription;
    store.save_with_key(app.engine.secrets.as_ref(), assistant, key.as_deref()).map_err(text)?;
    app.engine.forget_cooldown(agent);
    // A plan and pay per use do not offer the same models.
    if billed.is_some_and(|billed| billed != subscription) {
        update_state(&app, |state| {
            state.worker_models.remove(agent.raw());
            Ok(())
        })?;
        app.limits.lock().unwrap().remove(&agent);
    }
    if pending.is_some() {
        let mut held = app.pending_openrouter.lock().unwrap();
        if *held == pending {
            *held = None;
        }
    }
    Ok(())
}

#[tauri::command(async)]
fn remove_assistant(app: State<'_, App>, agent: String) -> Reply<()> {
    let agent = parse_agent(&agent)?;
    ApiAssistantStore::new(&app.engine.root).remove_with_key(app.engine.secrets.as_ref(), agent).map_err(text)
}

/// A paused assistant keeps its key and settings.
#[tauri::command(async)]
fn set_assistant_enabled(app: State<'_, App>, agent: String, enabled: bool) -> Reply<()> {
    let store = ApiAssistantStore::new(&app.engine.root);
    let mut assistant = store.load(parse_agent(&agent)?).map_err(text)?.ok_or("Save this assistant first.")?;
    assistant.enabled = enabled;
    store.save(assistant).map_err(text)
}

/// A real request, billed unless it runs on a plan. It runs only from an explicit button.
#[tauri::command(async)]
fn test_assistant(app: State<'_, App>, agent: String) -> Reply<String> {
    let agent = parse_agent(&agent)?;
    let engine = &app.engine;
    let model = load_state(&app)?.worker_models.get(agent.raw()).cloned();
    let answer = if engine.runner(agent).is_some() {
        native::test(engine, agent, model)
    } else {
        let mut assistant = ApiAssistantStore::new(&engine.root).load(agent).map_err(text)?.ok_or("Save this assistant first.")?;
        assistant.model = model.unwrap_or(assistant.model);
        ApiWorker { engine, transport: engine.transport.clone(), stop_file: None }.run(&assistant, "Reply with exactly: ready", None, 60)
    };
    // A task that holds this assistant says nothing against it.
    if answer.as_ref().is_err_and(|error| error.is_busy()) {
        return answer.map_err(text);
    }
    engine.note_answer(agent, &answer);
    update_state(&app, |state| {
        match answer {
            Ok(_) => state.tested_assistants.insert(agent.raw().to_string(), chrono::Utc::now()),
            Err(_) => state.tested_assistants.remove(agent.raw()),
        };
        Ok(())
    })?;
    answer.map_err(text)
}

#[tauri::command(async)]
fn list_models(app: State<'_, App>, agent: String, key: Option<String>, endpoint: Option<String>) -> Reply<Vec<String>> {
    let agent = parse_agent(&agent)?;
    if app.engine.runner(agent).is_some() && key.is_none() && endpoint.is_none() {
        return official_models::list(&app.engine, agent).map_err(text);
    }
    let saved = ApiAssistantStore::new(&app.engine.root).load(agent).map_err(text)?.unwrap_or_else(|| ApiAssistant::preset(agent));
    // A typed key may go only to the endpoint displayed next to it.
    let mut assistant = saved.with_form_endpoint(endpoint.as_deref()).map_err(text)?;
    if assistant.model.is_empty() {
        assistant.model = "placeholder".to_string();
    }
    let mut engine = app.engine.clone();
    let supplied = key.filter(|value| !value.is_empty()).or_else(|| app.pending_openrouter.lock().unwrap().clone().filter(|_| agent == Agent::Openrouter));
    if let Some(key) = supplied {
        let scratch = secrets::MemorySecrets::default();
        secrets::SecretStore::set(&scratch, &assistant.key_account(), &key).map_err(text)?;
        engine.secrets = Arc::new(scratch);
    }
    ApiWorker { engine: &engine, transport: engine.transport.clone(), stop_file: None }.models(&assistant).map_err(text)
}

#[tauri::command(async)]
fn set_worker_model(app: State<'_, App>, agent: String, model: Option<String>) -> Reply<()> {
    let agent = parse_agent(&agent)?;
    if model.as_deref().is_some_and(|value| !valid_model(value)) {
        return Err("Invalid worker model identifier.".to_string());
    }
    update_state(&app, |state| {
        match model {
            Some(value) => state.worker_models.insert(agent.raw().to_string(), value),
            None => state.worker_models.remove(agent.raw()),
        };
        Ok(())
    })?;
    Ok(())
}

#[tauri::command(async)]
fn openrouter_sign_in(window: tauri::Window, app: State<'_, App>) -> Reply<()> {
    app.cancel.store(false, Ordering::SeqCst);
    let arabic = load_state(&app)?.arabic;
    let opener = window.clone();
    let open = move |url: &str| opener.opener().open_url(url.to_string(), None::<&str>).is_ok();
    let key = openrouter::sign_in(arabic, Duration::from_secs(180), &open, &app.cancel, &app.engine.transport).map_err(text)?;
    *app.pending_openrouter.lock().unwrap() = Some(key);
    Ok(())
}

fn skills_target(app: &App, scope: Scope, directory: Option<String>) -> Reply<ProjectSkills> {
    match scope {
        Scope::AllProjects => Ok(ProjectSkills::global(&app.engine.home)),
        Scope::Project => {
            let directory = directory.ok_or("Choose a project folder.")?;
            ProjectSkills::validated_project(&app.engine, &directory).map_err(text)
        }
    }
}

#[tauri::command(async)]
fn skills_list(app: State<'_, App>, scope: Scope, directory: Option<String>) -> Reply<Vec<Value>> {
    let target = match (scope, directory.as_ref()) {
        (Scope::Project, None) => None,
        _ => Some(skills_target(&app, scope, directory)?),
    };
    skills::catalog()
        .map_err(text)?
        .into_iter()
        .map(|item| {
            let status = target.as_ref().map(|target| target.status(&item));
            let mut value = serde_json::to_value(&item).map_err(text)?;
            value["status"] = json!(status);
            value["sourceUrl"] = json!(item.source_url());
            value["fileCount"] = json!(item.files.len());
            Ok(value)
        })
        .collect()
}

#[tauri::command(async)]
fn skills_preview(app: State<'_, App>, id: String, scope: Scope, directory: Option<String>) -> Reply<Value> {
    let catalog = skills::catalog().map_err(text)?;
    let item = catalog.iter().find(|item| item.id == id).ok_or("Unknown skill.")?;
    let target = skills_target(&app, scope, directory)?;
    let contents = item.download(&app.engine.transport).map_err(text)?;
    let plan = target.plan(item, &contents, &catalog).map_err(text)?;
    let reply = json!({
        "id": item.id,
        "name": item.name,
        "author": item.author,
        "license": item.license,
        "sourceUrl": item.source_url(),
        "destination": plan.directory,
        "scope": plan.scope,
        "warnings": plan.warnings,
        "requirements": item.requirements,
        "writes": plan.writes.iter().map(|write| write.path.clone()).collect::<Vec<_>>(),
        "preview": plan.preview,
        "hasScripts": item.has_scripts,
        "hasHooks": item.has_hooks,
    });
    app.plans.lock().unwrap().insert(id, (plan, target));
    Ok(reply)
}

#[tauri::command(async)]
fn skills_install(app: State<'_, App>, id: String) -> Reply<()> {
    let (plan, target) = app.plans.lock().unwrap().remove(&id).ok_or("Review the installation again.")?;
    target.install(&plan).map_err(text)
}

#[tauri::command(async)]
fn daily_load(app: State<'_, App>, refresh: bool) -> Value {
    let page = load_daily(&DailyStore::new(&app.engine.root), &app.engine.transport, refresh, chrono::Utc::now());
    let names: Value = daily::SOURCES.iter().map(|source| (source.id.to_string(), json!(source.name))).collect::<serde_json::Map<_, _>>().into();
    json!({"snapshot": page.snapshot, "reading": page.reading, "issues": page.issues, "sources": names})
}

#[tauri::command(async)]
fn daily_mark(app: State<'_, App>, article: daily::DailyArticle, saved: Option<bool>, read: Option<bool>) -> Reply<Value> {
    let store = DailyStore::new(&app.engine.root);
    let mut reading = store.reading().map_err(text)?;
    if let Some(saved) = saved {
        if saved && daily::valid_bookmark(&article, chrono::Utc::now()) {
            reading.saved.insert(article.url.clone());
            reading.bookmarks.retain(|known| known.url != article.url);
            reading.bookmarks.push(article.clone());
        } else if !saved {
            reading.saved.remove(&article.url);
            reading.bookmarks.retain(|known| known.url != article.url);
        }
    }
    if read == Some(true) {
        reading.read.insert(article.url.clone());
    }
    store.save_reading(&reading).map_err(text)?;
    serde_json::to_value(shown_reading(reading, chrono::Utc::now())).map_err(text)
}

#[tauri::command(async)]
fn daily_brief(article: daily::DailyArticle, arabic: bool) -> String {
    daily::task_prompt(&article, arabic)
}

#[tauri::command(async)]
fn remove_my_data(app: State<'_, App>) -> Reply<()> {
    let arabic = load_state(&app).is_ok_and(|state| state.arabic);
    fawaly_core::native::sweep_stale_worker_folders();
    remove_app_data(&link(&app), arabic).map_err(text)
}

fn main() {
    let mut engine = Engine::live().expect("application data folder");
    engine.helper = paths::ensure_private_dir(&engine.root).ok().and_then(|()| engine_source().ok()).and_then(|source| client_link::prepare_launcher(&engine, &source).ok());
    // Before the page asks for the settings, so that it shows what was saved last.
    let restored = WorkshopStore::new(&engine.root).repair(chrono::Utc::now()).ok().flatten();
    let background = engine.clone();
    let state = App { engine, cancel: Arc::new(AtomicBool::new(false)), plans: Mutex::new(HashMap::new()), pending_openrouter: Mutex::new(None), limits: Mutex::new(HashMap::new()) };
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .setup(move |app| {
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.set_focus();
            }
            app.manage(work::Restored(restored));
            // Runs apart from startup, because a failure here must never hold up the window.
            let handle = app.handle().clone();
            std::thread::spawn(move || {
                if let Ok(source) = engine_source() {
                    if matches!(restore_team_link(&ClientLink::new(background.clone()), &source), Ok(true)) {
                        let _ = handle.emit("team-reconnected", ());
                    }
                }
                work::look_after(&handle, background);
            });
            Ok(())
        })
        .manage(state)
        .invoke_handler(tauri::generate_handler![
            bootstrap, list_services, team_health, repair_team, selftest_report, set_preferences, save_team, check_team, commit_team, save_rules, set_role, move_worker,
            finish_onboarding, cancel_operation, prepare_service, sign_in, sign_in_primary, sign_out, connect_team, connection_status, primary_access, tool_guide,
            disconnect_team, choose_project, pick_folder, revoke_project, open_link, save_assistant, remove_assistant, set_assistant_enabled, test_assistant, list_models,
            set_worker_model, openrouter_sign_in, skills_list, skills_preview, skills_install, daily_load, daily_mark, daily_brief, remove_my_data,
            work::activity, work::stop_job, work::task_changes, work::task_diff, work::undo_plan, work::undo_task, work::send_notes, work::settle, work::long_work_control,
            work::allow_folder, work::relay, work::first_task, work::open_first_page, work::open_folder, work::problem_report, work::send_problem_report, work::check_updates, work::plan_limits,
            work::restored_settings
        ])
        .run(tauri::generate_context!())
        .expect("error while running the application");
}
