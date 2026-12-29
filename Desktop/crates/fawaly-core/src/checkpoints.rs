//! What a project looked like before and after each worker, so that one task can be taken
//! back. It needs no Git and leaves Git alone.

use crate::changes::{Changes, Inventory, Stamp};
use crate::engine::Engine;
use crate::{paths, Error, Result};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::fs::{File, OpenOptions, TryLockError};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::SystemTime;
use uuid::Uuid;

/// One file as it was. `saved` is false when there was no room for a copy of it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Kept {
    pub stamp: Stamp,
    pub saved: bool,
}

/// None stands for "there was no such file".
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Change {
    pub path: String,
    pub before: Option<Kept>,
    pub after: Option<Kept>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Record {
    pub job: Uuid,
    pub project: PathBuf,
    pub finished: DateTime<Utc>,
    pub changes: Vec<Change>,
    pub new_folders: Vec<String>,
    pub removed_folders: Vec<String>,
    /// When the user took the task back. None again after they changed their mind.
    pub undone: Option<DateTime<Utc>>,
    /// The task ended without saying so. What changed until that was found out is in here
    /// too, whoever did it.
    pub uncertain: bool,
}

/// What taking a task back, or bringing it back, would do now.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Plan {
    pub ready: Vec<Change>,
    /// Someone changed these since. They are never overwritten.
    pub changed_since: Vec<String>,
    /// There is no copy of these to go back to.
    pub not_saved: Vec<String>,
}

impl Plan {
    pub fn complete(&self) -> bool {
        self.changed_since.is_empty() && self.not_saved.is_empty()
    }
}

/// The project as it was when a worker began, for one that never came back to say so.
#[derive(Serialize, Deserialize)]
struct Opened {
    project: PathBuf,
    owned: Option<Vec<String>>,
    files: HashMap<String, Stamp>,
    folders: BTreeSet<String>,
    unsaved: HashSet<String>,
}

pub const DAYS: i64 = 30;

#[derive(Clone)]
pub struct Checkpoints {
    engine: Engine,
    largest_copy: u64,
    most_copied: u64,
}

/// Whether a path is one of these or inside one of them. Without any, it always is.
pub fn owns(files: Option<&[String]>, path: &str) -> bool {
    files.is_none_or(|files| files.iter().any(|file| path == file || path.strip_prefix(file.as_str()).is_some_and(|rest| rest.starts_with('/'))))
}

/// A task under way. It keeps what it may need from being tidied away.
pub struct Point {
    store: Checkpoints,
    job: Uuid,
    opened: Opened,
    _lock: File,
}

impl Point {
    /// A task whose changes could not be kept is still a finished task.
    pub fn finish(&self, after: &Inventory, changed: &[String]) {
        let _ = self.store.finish(self.job, &self.opened, after, changed, false);
    }
}

impl Checkpoints {
    pub fn new(engine: &Engine) -> Self {
        Self { engine: engine.clone(), largest_copy: 50_000_000, most_copied: 1_000_000_000 }
    }

    fn folder(&self) -> PathBuf {
        self.engine.root.join("checkpoints")
    }

    fn copies(&self) -> PathBuf {
        self.folder().join("copies")
    }

    fn opened_file(&self, job: Uuid) -> PathBuf {
        self.folder().join("open").join(job.to_string())
    }

    fn record_file(&self, job: Uuid) -> PathBuf {
        self.folder().join("tasks").join(job.to_string())
    }

    /// Saves the project before a worker may touch it. Files that are the same as the last
    /// time are not copied again.
    pub fn begin(&self, job: Uuid, project: &Path, now: &Inventory, owned: Option<Vec<String>>) -> Result<Point> {
        for name in ["copies", "open", "tasks"] {
            paths::ensure_private_dir(&self.folder().join(name))?;
        }
        let lock = self.lock_file()?;
        lock.lock_shared()?;
        let unsaved = self.keep(now.files.iter(), project);
        let opened = Opened { project: project.to_path_buf(), owned, files: now.files.clone(), folders: now.folders.clone(), unsaved };
        paths::write_atomic(&self.opened_file(job), &serde_json::to_vec(&opened)?)?;
        Ok(Point { store: self.clone(), job, opened, _lock: lock })
    }

    fn finish(&self, job: Uuid, before: &Opened, after: &Inventory, changed: &[String], uncertain: bool) -> Result<()> {
        let lost = self.keep(changed.iter().filter_map(|path| after.files.get_key_value(path)), &before.project);
        let changes: Vec<Change> = changed
            .iter()
            .map(|path| Change {
                path: path.clone(),
                before: before.files.get(path).map(|stamp| Kept { stamp: *stamp, saved: !before.unsaved.contains(path) }),
                after: after.files.get(path).map(|stamp| Kept { stamp: *stamp, saved: !lost.contains(path) }),
            })
            .collect();
        // A folder belongs to this task when one of its files does.
        let above: BTreeSet<&str> = changed.iter().flat_map(|path| path.match_indices('/').map(|(end, _)| &path[..end])).collect();
        let own = |folders: &BTreeSet<String>, others: &BTreeSet<String>| folders.iter().filter(|folder| !others.contains(*folder) && above.contains(folder.as_str())).cloned().collect();
        if !changes.is_empty() {
            self.write(&Record {
                job,
                project: before.project.clone(),
                finished: Utc::now(),
                changes,
                new_folders: own(&after.folders, &before.folders),
                removed_folders: own(&before.folders, &after.folders),
                undone: None,
                uncertain,
            })?;
        }
        let _ = std::fs::remove_file(self.opened_file(job));
        Ok(())
    }

    /// Finishes the record of a task whose process ended in the middle. None when there is none.
    pub fn recover(&self, job: Uuid) -> Option<Changes> {
        let open: Opened = serde_json::from_slice(&std::fs::read(self.opened_file(job)).ok()?).ok()?;
        let _lock = self.share().ok()?;
        let after = Inventory::read(&open.project)?;
        let changed: Vec<String> = after.changed_since(&open.files).into_iter().filter(|path| owns(open.owned.as_deref(), path)).collect();
        let _ = self.finish(job, &open, &after, &changed, true);
        Some(Changes::new(&changed))
    }

    // Going back

    pub fn load(&self, job: Uuid) -> Option<Record> {
        serde_json::from_slice(&std::fs::read(self.record_file(job)).ok()?).ok()
    }

    /// The tasks whose changes can still be shown.
    pub fn kept(&self) -> HashSet<Uuid> {
        names(&self.folder().join("tasks")).iter().filter_map(|name| name.parse().ok()).collect()
    }

    fn write(&self, record: &Record) -> Result<()> {
        paths::write_atomic(&self.record_file(record.job), &serde_json::to_vec(record)?)
    }

    /// A copy of a file as it was, to show it. None when there is none.
    pub fn copy(&self, path: &str, kept: Option<&Kept>, project: &Path) -> Option<PathBuf> {
        let kept = kept.filter(|kept| kept.saved)?;
        let file = self.copies().join(key(project, path, &kept.stamp));
        file.symlink_metadata().is_ok().then_some(file)
    }

    /// Takes the task back, or brings it back when it was taken back. Changes nothing.
    pub fn plan(&self, record: &Record) -> Result<Plan> {
        let now = Inventory::read(&record.project).ok_or_else(|| Error::invalid("The project folder could not be read."))?;
        let mut plan = Plan::default();
        for change in &record.changes {
            let (from, to) = if record.undone.is_none() { (&change.after, &change.before) } else { (&change.before, &change.after) };
            let current = now.files.get(&change.path);
            if self.same(&change.path, current, to.as_ref(), &record.project) {
                continue;
            }
            if !self.same(&change.path, current, from.as_ref(), &record.project) {
                plan.changed_since.push(change.path.clone());
            // Without a copy of both, a failure in the middle could not be put right.
            } else if [from, to].iter().all(|side| side.is_none() || self.copy(&change.path, side.as_ref(), &record.project).is_some()) {
                plan.ready.push(change.clone());
            } else {
                plan.not_saved.push(change.path.clone());
            }
        }
        Ok(plan)
    }

    /// A file that was saved again without a change, or put back by this app, has a new time.
    fn same(&self, path: &str, current: Option<&Stamp>, kept: Option<&Kept>, project: &Path) -> bool {
        let (Some(current), Some(kept)) = (current, kept) else { return current.is_none() && kept.is_none() };
        if *current == kept.stamp {
            return true;
        }
        if (current.size, current.mode, current.link) != (kept.stamp.size, kept.stamp.mode, kept.stamp.link) {
            return false;
        }
        self.copy(path, Some(kept), project).is_some_and(|copy| same_content(&project.join(path), &copy, current.link))
    }

    /// Takes the task back, or brings it back. Files that changed since stay as they are,
    /// and unless the user agreed to that with `partly`, nothing happens at all.
    pub fn turn(&self, job: Uuid, partly: bool) -> Result<Record> {
        let mut record = self.load(job).ok_or_else(|| Error::invalid("This task can no longer be taken back."))?;
        let _project = self.engine.lock_project(&record.project)?;
        let _lock = self.share()?;
        let plan = self.plan(&record)?;
        if !partly && !plan.complete() {
            return Err(Error::invalid("Some of these files changed after this task."));
        }
        let back = record.undone.is_none();
        let emptied = |back: bool| if back { &record.new_folders } else { &record.removed_folders };
        if let Err(error) = self.place_all(&plan.ready, back, emptied(back), &record.project) {
            let _ = self.place_all(&plan.ready, !back, emptied(!back), &record.project);
            return Err(error);
        }
        record.undone = back.then(Utc::now);
        self.write(&record)?;
        Ok(record)
    }

    /// What goes comes first, then the folders that are empty now. So a file can take the
    /// place of a folder, or of itself under a name with other capital letters.
    fn place_all(&self, changes: &[Change], before: bool, emptied: &[String], project: &Path) -> Result<()> {
        let wanted: Vec<(&str, Option<&Kept>)> = changes.iter().map(|change| (change.path.as_str(), if before { change.before.as_ref() } else { change.after.as_ref() })).collect();
        for (path, _) in wanted.iter().filter(|(_, kept)| kept.is_none()) {
            self.place(path, None, project)?;
        }
        for folder in emptied.iter().rev() {
            // Fails, as it should, while something is in it.
            let _ = std::fs::remove_dir(project.join(folder));
        }
        for (path, kept) in wanted.iter().filter(|(_, kept)| kept.is_some()) {
            self.place(path, *kept, project)?;
        }
        Ok(())
    }

    /// Puts one file in place in a single step, or removes it.
    fn place(&self, path: &str, kept: Option<&Kept>, project: &Path) -> Result<()> {
        let failed = || Error::invalid("A project file could not be put back. Everything is as it was.");
        let mut steps: Vec<&str> = path.split('/').collect();
        let name = steps.pop().ok_or_else(failed)?;
        // A folder that became a link could lead out of the project.
        let mut parent = project.to_path_buf();
        for step in steps {
            parent.push(step);
            match parent.symlink_metadata() {
                Ok(info) if info.is_dir() => {}
                Ok(_) => return Err(failed()),
                Err(_) if kept.is_none() => return Ok(()),
                Err(_) => std::fs::create_dir(&parent).map_err(|_| failed())?,
            }
        }
        let target = parent.join(name);
        let Some(kept) = kept else {
            return match std::fs::remove_file(&target) {
                Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(failed()),
                _ => Ok(()),
            };
        };
        let copy = self.copy(path, Some(kept), project).ok_or_else(failed)?;
        let temporary = parent.join(format!(".fawaly-{}", Uuid::new_v4()));
        // Build tools compare times, so a file that changed must look changed.
        let placed = duplicate(&copy, &temporary, kept.stamp.link).and_then(|()| finish_copy(&temporary, &kept.stamp)).and_then(|()| std::fs::rename(&temporary, &target));
        placed.map_err(|_| {
            let _ = std::fs::remove_file(&temporary);
            failed()
        })
    }

    /// Copies what is not there yet. Gives back the files that could not be copied.
    fn keep<'a>(&self, files: impl Iterator<Item = (&'a String, &'a Stamp)>, project: &Path) -> HashSet<String> {
        let copies = self.copies();
        let there: HashSet<String> = names(&copies).into_iter().collect();
        let mut lost = HashSet::new();
        let mut room = self.most_copied;
        for (path, stamp) in files {
            let key = key(project, path, stamp);
            if there.contains(&key) {
                continue;
            }
            let source = project.join(path);
            let temporary = copies.join(format!(".{}", Uuid::new_v4()));
            let fits = stamp.link || stamp.size <= self.largest_copy.min(room);
            let copied = fits
                && is_plain(&source, stamp.link)
                && duplicate(&source, &temporary, stamp.link).is_ok()
                // It may have been written to in the meantime, and is then not that version.
                && source.symlink_metadata().is_ok_and(|info| Stamp::of(&info) == *stamp)
                && std::fs::rename(&temporary, copies.join(&key)).is_ok();
            if copied {
                room = room.saturating_sub(stamp.size);
            } else {
                let _ = std::fs::remove_file(&temporary);
                lost.insert(path.clone());
            }
        }
        lost
    }

    fn lock_file(&self) -> Result<File> {
        Ok(OpenOptions::new().create(true).truncate(false).read(true).write(true).open(self.folder().join("lock"))?)
    }

    fn share(&self) -> Result<File> {
        let lock = self.lock_file()?;
        match lock.try_lock_shared() {
            Ok(()) => Ok(lock),
            Err(TryLockError::WouldBlock) => Err(Error::busy("The saved project versions are being tidied. Retry in a moment.")),
            Err(TryLockError::Error(error)) => Err(error.into()),
        }
    }

    /// Forgets tasks older than a month and every copy no task needs. Not while one runs.
    pub fn trim(&self, now: DateTime<Utc>) {
        if !self.folder().is_dir() {
            return;
        }
        let Ok(lock) = self.lock_file() else { return };
        if lock.try_lock().is_err() {
            return;
        }
        let mut needed = HashSet::new();
        for job in self.kept() {
            match self.load(job).filter(|record| record.undone.map_or(record.finished, |undone| undone.max(record.finished)) > now - Duration::days(DAYS)) {
                Some(record) => {
                    for change in &record.changes {
                        needed.extend([&change.before, &change.after].into_iter().flatten().map(|kept| key(&record.project, &change.path, &kept.stamp)));
                    }
                }
                None => drop(std::fs::remove_file(self.record_file(job))),
            }
        }
        // Whoever opened these is gone, because the lock is free. `recover` may still need them.
        for name in names(&self.folder().join("open")) {
            let file = self.folder().join("open").join(name);
            let fresh = file.metadata().and_then(|info| info.modified()).is_ok_and(|changed| DateTime::<Utc>::from(changed) > now - Duration::days(1));
            match std::fs::read(&file).ok().filter(|_| fresh).and_then(|data| serde_json::from_slice::<Opened>(&data).ok()) {
                Some(open) => needed.extend(open.files.iter().map(|(path, stamp)| key(&open.project, path, stamp))),
                None => drop(std::fs::remove_file(&file)),
            }
        }
        for name in names(&self.copies()) {
            if !needed.contains(&name) {
                let _ = std::fs::remove_file(self.copies().join(name));
            }
        }
    }
}

fn names(folder: &Path) -> Vec<String> {
    std::fs::read_dir(folder).map(|entries| entries.flatten().filter_map(|entry| entry.file_name().into_string().ok()).collect()).unwrap_or_default()
}

fn key(project: &Path, path: &str, stamp: &Stamp) -> String {
    let text = format!("{}\0{path}\0{}\0{}\0{}\0{}", project.display(), stamp.size, stamp.seconds, stamp.nanoseconds, stamp.mode);
    hex::encode(&Sha256::digest(text.as_bytes())[..16])
}

/// A pipe or a device would never end.
fn is_plain(path: &Path, link: bool) -> bool {
    path.symlink_metadata().is_ok_and(|info| if link { info.is_symlink() } else { info.is_file() })
}

fn duplicate(from: &Path, to: &Path, link: bool) -> std::io::Result<()> {
    if link {
        #[cfg(unix)]
        return std::os::unix::fs::symlink(std::fs::read_link(from)?, to);
        // Windows lets only administrators and developers make one.
        #[cfg(not(unix))]
        return Err(std::io::ErrorKind::Unsupported.into());
    }
    std::fs::copy(from, to)?;
    // A copy that is locked could never be removed.
    #[cfg(windows)]
    {
        let mut permissions = std::fs::metadata(to)?.permissions();
        #[allow(clippy::permissions_set_readonly_false)]
        permissions.set_readonly(false);
        std::fs::set_permissions(to, permissions)?;
    }
    Ok(())
}

fn finish_copy(file: &Path, stamp: &Stamp) -> std::io::Result<()> {
    if stamp.link {
        return Ok(());
    }
    #[cfg(unix)]
    std::fs::set_permissions(file, std::os::unix::fs::PermissionsExt::from_mode(stamp.mode & 0o7777 | 0o200))?;
    OpenOptions::new().write(true).open(file)?.set_modified(SystemTime::now())?;
    #[cfg(unix)]
    std::fs::set_permissions(file, std::os::unix::fs::PermissionsExt::from_mode(stamp.mode & 0o7777))?;
    #[cfg(not(unix))]
    if stamp.mode == 1 {
        let mut permissions = std::fs::metadata(file)?.permissions();
        permissions.set_readonly(true);
        std::fs::set_permissions(file, permissions)?;
    }
    Ok(())
}

fn same_content(one: &Path, other: &Path, link: bool) -> bool {
    if link {
        return std::fs::read_link(one).ok() == std::fs::read_link(other).ok();
    }
    let (Ok(mut one), Ok(mut other)) = (File::open(one), File::open(other)) else { return false };
    let read = |file: &mut File| {
        let mut part = Vec::new();
        file.take(1 << 20).read_to_end(&mut part).ok().map(|_| part)
    };
    loop {
        match (read(&mut one), read(&mut other)) {
            (Some(first), Some(second)) if first == second => {
                if first.is_empty() {
                    return true;
                }
            }
            _ => return false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secrets::MemorySecrets;
    use std::sync::Arc;

    struct Fixture {
        _base: tempfile::TempDir,
        project: PathBuf,
        store: Checkpoints,
    }

    impl Fixture {
        fn new() -> Self {
            let base = tempfile::tempdir().unwrap();
            let home = dunce::canonicalize(base.path()).unwrap();
            let project = home.join("project");
            std::fs::create_dir_all(project.join("src")).unwrap();
            let engine = Engine::with(home.join("data"), home, Arc::new(MemorySecrets::default()));
            Self { _base: base, project, store: Checkpoints::new(&engine) }
        }

        fn write(&self, path: &str, text: &str) {
            let file = self.project.join(path);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, text).unwrap();
        }

        fn read(&self, path: &str) -> Option<String> {
            std::fs::read_to_string(self.project.join(path)).ok()
        }

        fn task(&self, work: impl FnOnce()) -> Uuid {
            let job = Uuid::new_v4();
            let before = Inventory::read(&self.project).unwrap();
            let point = self.store.begin(job, &self.project, &before, None).unwrap();
            work();
            let after = Inventory::read(&self.project).unwrap();
            point.finish(&after, &after.changed_since(&before.files));
            job
        }
    }

    #[test]
    fn a_task_is_taken_back_and_brought_back_exactly() {
        let fixture = Fixture::new();
        fixture.write("src/edited.txt", "before");
        fixture.write("old/removed.txt", "gone");
        let job = fixture.task(|| {
            fixture.write("src/edited.txt", "after, and longer");
            fixture.write("new/deep/made.txt", "made");
            std::fs::remove_dir_all(fixture.project.join("old")).unwrap();
        });
        let taken = fixture.store.turn(job, false).unwrap();
        assert!(taken.undone.is_some());
        assert_eq!(fixture.read("src/edited.txt").as_deref(), Some("before"));
        assert_eq!(fixture.read("old/removed.txt").as_deref(), Some("gone"));
        assert!(!fixture.project.join("new").exists(), "its empty folders go too");
        assert!(fixture.store.turn(job, false).unwrap().undone.is_none());
        assert_eq!(fixture.read("src/edited.txt").as_deref(), Some("after, and longer"));
        assert_eq!(fixture.read("new/deep/made.txt").as_deref(), Some("made"));
        assert!(!fixture.project.join("old").exists());
    }

    #[test]
    fn a_later_change_is_never_overwritten() {
        let fixture = Fixture::new();
        fixture.write("a.txt", "one");
        fixture.write("b.txt", "one");
        let job = fixture.task(|| {
            fixture.write("a.txt", "two!");
            fixture.write("b.txt", "two!");
        });
        fixture.write("a.txt", "the user's own");
        let plan = fixture.store.plan(&fixture.store.load(job).unwrap()).unwrap();
        assert_eq!(plan.changed_since, ["a.txt"]);
        assert!(fixture.store.turn(job, false).is_err());
        assert_eq!(fixture.read("b.txt").as_deref(), Some("two!"), "nothing happens without the user's word");
        fixture.store.turn(job, true).unwrap();
        assert_eq!(fixture.read("a.txt").as_deref(), Some("the user's own"));
        assert_eq!(fixture.read("b.txt").as_deref(), Some("one"));
    }

    #[test]
    fn a_file_without_a_copy_is_said_to_have_none() {
        let mut fixture = Fixture::new();
        fixture.store.largest_copy = 3;
        fixture.write("big.txt", "large");
        let job = fixture.task(|| fixture.write("big.txt", "x"));
        let plan = fixture.store.plan(&fixture.store.load(job).unwrap()).unwrap();
        assert_eq!(plan.not_saved, ["big.txt"]);
        assert!(plan.ready.is_empty());
    }

    #[test]
    fn a_task_that_never_ended_is_recovered_as_uncertain() {
        let fixture = Fixture::new();
        fixture.write("a.txt", "one");
        let job = Uuid::new_v4();
        let before = Inventory::read(&fixture.project).unwrap();
        drop(fixture.store.begin(job, &fixture.project, &before, Some(vec!["src".into()])).unwrap());
        fixture.write("a.txt", "someone else's");
        fixture.write("src/part.txt", "half");
        assert_eq!(fixture.store.recover(job).unwrap().files, ["src/part.txt"]);
        assert!(fixture.store.load(job).unwrap().uncertain);
        assert!(fixture.store.recover(job).is_none());
    }

    #[test]
    fn copies_go_once_no_task_needs_them() {
        let fixture = Fixture::new();
        fixture.write("a.txt", "one");
        fixture.write("untouched.txt", "same");
        let job = fixture.task(|| fixture.write("a.txt", "two!"));
        fixture.store.trim(Utc::now());
        assert_eq!(names(&fixture.store.copies()).len(), 2, "the file before and after");
        assert!(fixture.store.turn(job, false).is_ok());
        fixture.store.trim(Utc::now() + Duration::days(DAYS + 1));
        assert!(names(&fixture.store.copies()).is_empty() && fixture.store.kept().is_empty());
    }

    #[cfg(unix)]
    #[test]
    fn a_folder_that_became_a_link_leads_nowhere() {
        let fixture = Fixture::new();
        fixture.write("src/a.txt", "one");
        let job = fixture.task(|| std::fs::remove_file(fixture.project.join("src/a.txt")).unwrap());
        let outside = tempfile::tempdir().unwrap();
        std::fs::remove_dir(fixture.project.join("src")).unwrap();
        std::os::unix::fs::symlink(outside.path(), fixture.project.join("src")).unwrap();
        assert!(fixture.store.turn(job, true).is_err());
        assert_eq!(std::fs::read_dir(outside.path()).unwrap().count(), 0);
    }
}
