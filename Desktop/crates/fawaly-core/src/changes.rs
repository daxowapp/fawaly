//! What really changed in a project while a worker ran. A worker's own report is
//! only a claim, and one that says "done" may have changed nothing.
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashMap};
use std::path::Path;
use std::time::UNIX_EPOCH;

/// Beyond this many files the result is "unknown" instead of a guess.
const FILE_LIMIT: usize = 50_000;
/// How many names a result and the saved job carry.
pub const LISTED: usize = 200;
/// Git's own files are watched separately. Installed packages are not project work.
const SKIPPED: [&str; 2] = [".git", "node_modules"];

/// How one file looked from outside, without reading it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Stamp {
    pub size: u64,
    pub seconds: i64,
    pub nanoseconds: u32,
    pub mode: u32,
    pub link: bool,
}

impl Stamp {
    pub fn of(info: &std::fs::Metadata) -> Self {
        let (seconds, nanoseconds) = match info.modified().map(|time| time.duration_since(UNIX_EPOCH)) {
            Ok(Ok(since)) => (since.as_secs() as i64, since.subsec_nanos()),
            Ok(Err(before)) => (-(before.duration().as_secs() as i64), before.duration().subsec_nanos()),
            Err(_) => (0, 0),
        };
        #[cfg(unix)]
        let mode = std::os::unix::fs::MetadataExt::mode(info);
        #[cfg(not(unix))]
        let mode = u32::from(info.permissions().readonly());
        Self { size: info.len(), seconds, nanoseconds, mode, link: info.is_symlink() }
    }
}

/// Paths are relative to the project, with forward slashes on every system.
#[derive(Clone)]
pub struct Inventory {
    pub files: HashMap<String, Stamp>,
    pub folders: BTreeSet<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Changes {
    pub files: Vec<String>,
    pub total: usize,
}

impl Changes {
    pub fn new(all: &[String]) -> Self {
        Self { files: all.iter().take(LISTED).cloned().collect(), total: all.len() }
    }
}

impl Inventory {
    pub fn read(root: &Path) -> Option<Self> {
        Self::read_up_to(root, FILE_LIMIT)
    }

    fn read_up_to(root: &Path, limit: usize) -> Option<Self> {
        let mut found = Self { files: HashMap::new(), folders: BTreeSet::new() };
        let mut folders = vec![(root.to_path_buf(), String::new())];
        while let Some((folder, prefix)) = folders.pop() {
            for entry in std::fs::read_dir(&folder).ok()? {
                let entry = entry.ok()?;
                // Never follows a link, so nothing outside the project is read.
                let Ok(info) = entry.metadata() else { continue };
                // A name that is not text could not be told, compared or put back.
                let path = format!("{prefix}{}", entry.file_name().to_str()?);
                if info.is_dir() {
                    if !SKIPPED.iter().any(|name| entry.file_name() == *name) {
                        folders.push((entry.path(), format!("{path}/")));
                        found.folders.insert(path);
                    }
                } else {
                    found.files.insert(path, Stamp::of(&info));
                    if found.files.len() > limit {
                        return None;
                    }
                }
            }
        }
        Some(found)
    }

    pub fn changed_since(&self, before: &HashMap<String, Stamp>) -> Vec<String> {
        let written = self.files.iter().filter(|(path, stamp)| before.get(*path) != Some(*stamp)).map(|(path, _)| path);
        let removed = before.keys().filter(|path| !self.files.contains_key(*path));
        let mut all: Vec<String> = written.chain(removed).cloned().collect();
        all.sort();
        all
    }

    pub fn changes_since(&self, before: &Self) -> Changes {
        Changes::new(&self.changed_since(&before.files))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_written_and_removed_files_only() {
        let root = tempfile::tempdir().unwrap();
        for (name, text) in [("same.txt", "a"), ("edited.txt", "a"), ("removed.txt", "a"), ("src/deep.txt", "a"), (".git/config", "a")] {
            let path = root.path().join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        }
        let before = Inventory::read(root.path()).unwrap();
        assert_eq!(Inventory::read(root.path()).unwrap().changes_since(&before), Changes::default());
        std::fs::write(root.path().join("edited.txt"), "longer").unwrap();
        std::fs::write(root.path().join("src/new.txt"), "a").unwrap();
        std::fs::write(root.path().join(".git/config"), "longer").unwrap();
        std::fs::remove_file(root.path().join("removed.txt")).unwrap();
        let changes = Inventory::read(root.path()).unwrap().changes_since(&before);
        assert_eq!(changes.files, ["edited.txt", "removed.txt", "src/new.txt"]);
        assert_eq!(changes.total, 3);
        assert!(Inventory::read_up_to(root.path(), 2).is_none(), "a huge project is unknown, not unchanged");
    }
}
