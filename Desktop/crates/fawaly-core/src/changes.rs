//! What really changed in a project while a worker ran. A worker's own report is
//! only a claim, and one that says "done" may have changed nothing.
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// Beyond this many files the result is "unknown" instead of a guess.
const FILE_LIMIT: usize = 50_000;
/// How many names a result and the saved job carry.
const LISTED: usize = 200;
/// Git's own files are watched separately. Installed packages are not project work.
const SKIPPED: [&str; 2] = [".git", "node_modules"];

type Stamp = (u64, Option<SystemTime>);

pub struct Inventory(HashMap<PathBuf, Stamp>);

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Changes {
    pub files: Vec<String>,
    pub total: usize,
}

impl Inventory {
    pub fn read(root: &Path) -> Option<Self> {
        Self::read_up_to(root, FILE_LIMIT)
    }

    fn read_up_to(root: &Path, limit: usize) -> Option<Self> {
        let mut files = HashMap::new();
        let mut folders = vec![root.to_path_buf()];
        while let Some(folder) = folders.pop() {
            for entry in std::fs::read_dir(&folder).ok()? {
                let entry = entry.ok()?;
                // Never follows a link, so nothing outside the project is read.
                let Ok(info) = entry.metadata() else { continue };
                if info.is_dir() {
                    if !SKIPPED.iter().any(|name| entry.file_name() == *name) {
                        folders.push(entry.path());
                    }
                } else {
                    files.insert(entry.path().strip_prefix(root).ok()?.to_path_buf(), (info.len(), info.modified().ok()));
                    if files.len() > limit {
                        return None;
                    }
                }
            }
        }
        Some(Self(files))
    }

    pub fn changes_since(&self, before: &Self) -> Changes {
        let written = self.0.iter().filter(|(path, stamp)| before.0.get(*path) != Some(*stamp)).map(|(path, _)| path);
        let removed = before.0.keys().filter(|path| !self.0.contains_key(*path));
        let mut files: Vec<String> = written.chain(removed).map(|path| path.to_string_lossy().replace('\\', "/")).collect();
        files.sort();
        let total = files.len();
        files.truncate(LISTED);
        Changes { files, total }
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
