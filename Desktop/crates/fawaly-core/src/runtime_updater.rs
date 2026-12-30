//! Keeps the tools this app installed itself up to date. A tool the user installed is
//! theirs, and updates in its own way.

use crate::engine::Engine;
use crate::installer::{self, Offer, Staged};
use crate::model::Agent;
use crate::{paths, Error, Result};
use chrono::{DateTime, Duration as Span, Utc};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::time::{Duration, Instant};

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Record {
    /// The checksum of the release that is installed. None for one installed before it was saved.
    pub installed: Option<String>,
    /// A release that did not start on this computer. The old one stays until there is a
    /// newer one.
    pub refused: Option<String>,
    pub checked: Option<DateTime<Utc>>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    Current,
    Updated,
    Refused,
    Busy,
}

fn record_file(root: &Path, agent: Agent) -> PathBuf {
    root.join("runtimes").join(format!("{}.release.json", agent.raw()))
}

pub fn record(root: &Path, agent: Agent) -> Record {
    std::fs::read(record_file(root, agent)).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
}

/// Without this record a release is only downloaded once more than needed.
fn note(root: &Path, agent: Agent, change: impl FnOnce(&mut Record)) {
    let mut record = record(root, agent);
    change(&mut record);
    if let Ok(data) = serde_json::to_vec(&record) {
        let _ = paths::write_atomic(&record_file(root, agent), &data);
    }
}

pub fn note_installed(root: &Path, agent: Agent, checksum: &str) {
    note(root, agent, |record| *record = Record { installed: Some(checksum.to_string()), refused: None, checked: Some(Utc::now()) });
}

/// The app's own tools that nobody asked about for a day.
pub fn due(engine: &Engine, now: DateTime<Utc>) -> Vec<Agent> {
    Agent::NATIVE
        .into_iter()
        .filter(|agent| engine.runtime_dir(*agent).is_dir() && record(&engine.root, *agent).checked.is_none_or(|checked| checked > now || now - checked >= Span::days(1)))
        .collect()
}

/// Downloads that a quit or a crash cut off.
fn remove_leftovers(engine: &Engine) {
    for entry in std::fs::read_dir(engine.root.join("runtimes")).into_iter().flatten().flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        let stale = entry.metadata().and_then(|info| info.modified()).is_ok_and(|changed| changed.elapsed().is_ok_and(|age| age > Duration::from_secs(86_400)));
        if stale && (name.starts_with(".install-") || name.starts_with(".old-")) {
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

/// Replaces the tool between two of its tasks, and only with a release that matches its
/// publisher's checksum and starts on this computer.
pub fn update(engine: &Engine, agent: Agent, cancel: &AtomicBool) -> Result<Outcome> {
    update_with(engine, agent, Duration::from_secs(900), &|| installer::offer(agent), &|offer| installer::stage(engine, agent, offer, cancel))
}

fn update_with(engine: &Engine, agent: Agent, patience: Duration, offer: &dyn Fn() -> Result<Offer>, stage: &dyn Fn(&Offer) -> Result<Staged>) -> Result<Outcome> {
    remove_leftovers(engine);
    let offer = offer()?;
    let known = record(&engine.root, agent);
    // Saved before the download, so that whatever stops it costs one download a day at most.
    note(&engine.root, agent, |record| record.checked = Some(Utc::now()));
    if [&known.installed, &known.refused].into_iter().flatten().any(|checksum| *checksum == offer.checksum) {
        return Ok(Outcome::Current);
    }
    let staged = match stage(&offer) {
        Err(Error::Invalid(message)) if message == installer::DOES_NOT_START => {
            note(&engine.root, agent, |record| record.refused = Some(offer.checksum.clone()));
            return Ok(Outcome::Refused);
        }
        staged => staged?,
    };
    let deadline = Instant::now() + patience;
    loop {
        match engine.lock_assistant(agent) {
            Ok(_locks) => {
                staged.put_in_place(engine, agent)?;
                note_installed(&engine.root, agent, &offer.checksum);
                return Ok(Outcome::Updated);
            }
            Err(error) if !error.is_busy() => return Err(error),
            Err(_) if Instant::now() >= deadline => return Ok(Outcome::Busy),
            Err(_) => std::thread::sleep(Duration::from_millis(500).min(patience)),
        }
    }
}
