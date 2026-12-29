//! What the team did and is doing: tasks and their changes, long work, limits and updates.

use crate::{link, load_state, parse_agent, text, update_state, App, Reply};
use chrono::{DateTime, Utc};
use fawaly_core::bridge::Bridge;
use fawaly_core::checkpoints::{Checkpoints, Record};
use fawaly_core::file_diff::{self, Content};
use fawaly_core::log::{ConsultLog, TeamJobLog, WorkHistory};
use fawaly_core::long_work::{LongAction, LongWorkHost, LongWorkStatus};
use fawaly_core::plan_limits::PlanLimits;
use fawaly_core::problem_report::ProblemReport;
use fawaly_core::task_notes::TaskNote;
use fawaly_core::updates::{UpdateState, Updates, PAGE};
use fawaly_core::week_report::WeekReport;
use fawaly_core::{first_task as first, health, hooks, runtime_updater, Engine};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::time::Duration;
use tauri::{Emitter, State};
use tauri_plugin_opener::OpenerExt;
use uuid::Uuid;

/// When the settings had to be put back from a backup, the time of that backup.
pub struct Restored(pub Option<DateTime<Utc>>);

#[tauri::command]
pub fn restored_settings(restored: State<'_, Restored>) -> Option<DateTime<Utc>> {
    restored.0
}

fn parse_id(value: &str) -> Reply<Uuid> {
    Uuid::parse_str(value).map_err(|_| "Unknown task.".to_string())
}

fn bridge(app: &App) -> Bridge {
    let primary = load_state(app).ok().and_then(|state| state.team).map(|team| team.primary);
    Bridge::new(app.engine.clone(), primary)
}

/// Keeps the saved work going while the app is open, and does the housekeeping nobody waits for.
pub fn look_after(window: &tauri::AppHandle, engine: Engine) {
    let _ = Bridge::new(engine.clone(), None).mark_interrupted_jobs();
    let daily = engine.clone();
    std::thread::spawn(move || {
        let _ = WorkHistory::new(&daily.root).trim(Utc::now());
        Checkpoints::new(&daily).trim(Utc::now());
        let never = AtomicBool::new(false);
        loop {
            for agent in runtime_updater::due(&daily, Utc::now()) {
                let _ = runtime_updater::update(&daily, agent, &never);
            }
            std::thread::sleep(Duration::from_secs(3600));
        }
    });
    let updates = Updates::new(&engine.root);
    let transport = engine.transport.clone();
    let window = window.clone();
    std::thread::spawn(move || loop {
        let _ = window.emit("updates", updates.check(&transport, false, Utc::now()));
        std::thread::sleep(Duration::from_secs(3600));
    });
    let host = LongWorkHost::new(&engine);
    loop {
        host.ensure_running();
        std::thread::sleep(Duration::from_secs(5));
    }
}

#[tauri::command(async)]
pub fn activity(app: State<'_, App>) -> Reply<Value> {
    let root = &app.engine.root;
    let arabic = load_state(&app)?.arabic;
    let consults = ConsultLog::new(root);
    let _ = consults.expire_open();
    Ok(json!({
        "jobs": TeamJobLog::new(root).recent(500).map_err(text)?,
        "consults": consults.recent(200).map_err(text)?,
        "pulse": hooks::pulse(&app.engine).map_err(text)?,
        "longWork": LongWorkStatus::current(&app.engine, arabic).map_err(text)?,
        "week": WeekReport::read(root, Utc::now()).map_err(text)?,
        "kept": Checkpoints::new(&app.engine).kept(),
    }))
}

#[tauri::command(async)]
pub fn stop_job(app: State<'_, App>, id: String) -> Reply<()> {
    let id = parse_id(&id)?;
    TeamJobLog::new(&app.engine.root).get(id).map_err(text)?.ok_or("Unknown task.")?;
    app.engine.stop_now(id).map_err(text)
}

fn record(app: &App, id: &str) -> Reply<(Checkpoints, Record)> {
    let checkpoints = Checkpoints::new(&app.engine);
    let record = checkpoints.load(parse_id(id)?).ok_or("This task's changes are no longer kept.")?;
    Ok((checkpoints, record))
}

/// The files a task changed, without their contents.
#[tauri::command(async)]
pub fn task_changes(app: State<'_, App>, id: String) -> Reply<Value> {
    let (_, record) = record(&app, &id)?;
    let files: Vec<Value> = record
        .changes
        .iter()
        .map(|change| {
            let kind = match (&change.before, &change.after) {
                (None, _) => "added",
                (_, None) => "removed",
                _ => "changed",
            };
            json!({"path": change.path, "kind": kind})
        })
        .collect();
    Ok(json!({"project": record.project, "finished": record.finished, "undone": record.undone, "uncertain": record.uncertain, "files": files}))
}

#[tauri::command(async)]
pub fn task_diff(app: State<'_, App>, id: String, path: String) -> Reply<Content> {
    let (checkpoints, record) = record(&app, &id)?;
    let change = record.changes.iter().find(|change| change.path == path).ok_or("Unknown file.")?;
    let before = checkpoints.copy(&path, change.before.as_ref(), &record.project);
    let after = checkpoints.copy(&path, change.after.as_ref(), &record.project);
    // A side that existed but has no copy must not look like a file that was not there.
    if (change.before.is_some() && before.is_none()) || (change.after.is_some() && after.is_none()) {
        return Ok(Content::Missing);
    }
    Ok(file_diff::compare(before.as_deref(), after.as_deref()))
}

/// What taking the task back, or bringing it back, would do. Changes nothing.
#[tauri::command(async)]
pub fn undo_plan(app: State<'_, App>, id: String) -> Reply<Value> {
    let (checkpoints, record) = record(&app, &id)?;
    let plan = checkpoints.plan(&record).map_err(text)?;
    let ready: Vec<&str> = plan.ready.iter().map(|change| change.path.as_str()).collect();
    Ok(json!({"ready": ready, "changedSince": plan.changed_since, "notSaved": plan.not_saved, "undone": record.undone}))
}

#[tauri::command(async)]
pub fn undo_task(app: State<'_, App>, id: String, partly: bool) -> Reply<()> {
    let job = parse_id(&id)?;
    Checkpoints::new(&app.engine).turn(job, partly).map_err(text)?;
    settle_item(&app, format!("task:{job}"))
}

/// Starts a new task with the user's notes. It returns at once, and the page hears the result.
#[tauri::command(async)]
pub fn send_notes(window: tauri::Window, app: State<'_, App>, id: String, notes: Vec<TaskNote>) -> Reply<()> {
    let job = TeamJobLog::new(&app.engine.root).get(parse_id(&id)?).map_err(text)?.ok_or("Unknown task.")?;
    let (_, record) = record(&app, &id)?;
    if notes.is_empty() || notes.iter().any(|note| note.text.trim().is_empty()) {
        return Err("Write a note first.".to_string());
    }
    let bridge = bridge(&app);
    std::thread::spawn(move || {
        let sent = bridge.delegate_notes(&notes, &job, &record.project.to_string_lossy());
        let error = match sent {
            Ok(result) if result.status == "completed" => None,
            Ok(result) => Some(result.final_message),
            Err(error) => Some(error.to_string()),
        };
        let _ = window.emit("notes-finished", json!({"id": id, "error": error}));
    });
    Ok(())
}

fn settle_item(app: &App, id: String) -> Reply<()> {
    update_state(app, |state| {
        state.settled.retain(|known| *known != id);
        state.settled.push(id);
        let extra = state.settled.len().saturating_sub(200);
        state.settled.drain(..extra);
        Ok(())
    })?;
    Ok(())
}

/// The user has dealt with it, so it is not asked about again.
#[tauri::command(async)]
pub fn settle(app: State<'_, App>, id: String) -> Reply<()> {
    if id.len() > 120 {
        return Err("Unknown task.".to_string());
    }
    settle_item(&app, id)
}

#[tauri::command(async)]
pub fn long_work_control(app: State<'_, App>, id: String, action: String) -> Reply<()> {
    let action = LongAction::from_name(&action).ok_or("Unknown action.")?;
    bridge(&app).change_long_work(parse_id(&id)?, action).map_err(text)
}

/// Lets the workers change a folder that long work is waiting for. Only one that saved work
/// already names can be allowed this way. Any other goes through the folder picker.
#[tauri::command(async)]
pub fn allow_folder(app: State<'_, App>, path: String) -> Reply<()> {
    let wanted = LongWorkStatus::current(&app.engine, false).map_err(text)?.into_iter().filter_map(|work| work.workspace).any(|folder| folder == Path::new(&path));
    if !wanted {
        return Err("Choose a project folder.".to_string());
    }
    app.engine.allow_workspace(&path).map_err(text)?;
    Ok(())
}

/// Who gets each kind of work now, and who takes over from each of them.
#[tauri::command(async)]
pub fn relay(app: State<'_, App>) -> Value {
    let bridge = bridge(&app);
    fawaly_core::model::TASK_KINDS
        .into_iter()
        .map(|kind| {
            let (workers, reason) = bridge.relay(kind);
            (kind.to_string(), json!({"workers": workers, "reason": reason}))
        })
        .collect::<serde_json::Map<_, _>>()
        .into()
}

#[tauri::command(async)]
pub fn first_task(app: State<'_, App>) -> Reply<Value> {
    let arabic = load_state(&app)?.arabic;
    let made = first::run(&bridge(&app), arabic).map_err(text)?;
    Ok(json!({"job": made.job, "page": made.page}))
}

#[tauri::command(async)]
pub fn open_first_page(window: tauri::Window, app: State<'_, App>) -> Reply<()> {
    let page = first::folder(&app.engine).join("index.html");
    if !std::fs::symlink_metadata(&page).is_ok_and(|info| info.is_file()) {
        return Err("The page is no longer there.".to_string());
    }
    window.opener().open_path(page.to_string_lossy(), None::<&str>).map_err(text)
}

/// Shows a project the user approved, or one a finished task belongs to, in the file manager.
#[tauri::command(async)]
pub fn open_folder(window: tauri::Window, app: State<'_, App>, path: String) -> Reply<()> {
    let folder: PathBuf = app.engine.approved_workspace(&path).map_err(text)?;
    window.opener().open_path(folder.to_string_lossy(), None::<&str>).map_err(text)
}

fn report(app: &App) -> Reply<ProblemReport> {
    let issues = health::check(&link(app)).map_err(text)?;
    ProblemReport::read(&app.engine, issues).map_err(text)
}

/// The report the user reads before anything is sent.
#[tauri::command(async)]
pub fn problem_report(app: State<'_, App>, words: String) -> Reply<String> {
    Ok(report(&app)?.text(&words))
}

/// Opens a new, unsent issue. Returns whether the whole report fits in it.
#[tauri::command(async)]
pub fn send_problem_report(window: tauri::Window, app: State<'_, App>, words: String) -> Reply<bool> {
    let address = report(&app)?.address(&words);
    window.opener().open_url(address.url, None::<&str>).map_err(text)?;
    Ok(address.whole)
}

#[tauri::command(async)]
pub fn check_updates(app: State<'_, App>) -> Value {
    let state: UpdateState = Updates::new(&app.engine.root).check(&app.engine.transport, true, Utc::now());
    json!({"state": state, "page": PAGE})
}

/// Asks the providers that say how much of a plan is left, each at most every ten minutes.
#[tauri::command(async)]
pub fn plan_limits(app: State<'_, App>, agent: Option<String>) -> Reply<()> {
    let wanted = agent.as_deref().map(parse_agent).transpose()?;
    for agent in PlanLimits::READABLE.into_iter().filter(|agent| wanted.is_none_or(|wanted| wanted == *agent)) {
        let now = Utc::now();
        {
            let mut limits = app.limits.lock().unwrap();
            let known = limits.get(&agent).cloned();
            // Codex cannot be asked while it works, and then the last answer stays.
            if known.as_ref().is_some_and(|(asked, _)| now - *asked < chrono::Duration::minutes(10)) {
                continue;
            }
            limits.insert(agent, (now, known.and_then(|(_, read)| read)));
        }
        if let Some(read) = PlanLimits::read(&app.engine, agent) {
            app.engine.note_limits(agent, &read, now);
            app.limits.lock().unwrap().insert(agent, (now, Some(read)));
        }
    }
    Ok(())
}
