//! What the user wrote on the lines of a worker's changes.

use serde::Deserialize;

#[derive(Clone, Debug, Deserialize)]
pub struct TaskNote {
    pub path: String,
    pub old: Option<usize>,
    pub new: Option<usize>,
    pub line: String,
    pub text: String,
}

pub fn brief(notes: &[TaskNote], title: &str) -> String {
    let list: Vec<String> = notes
        .iter()
        .map(|note| {
            let place = match note.new {
                Some(line) => format!("line {line}"),
                None => format!("a line that was removed (it was line {})", note.old.unwrap_or(0)),
            };
            let line: String = note.line.chars().take(300).collect();
            format!("- {}, {place}\n  The line: {line}\n  The user's note: {}", note.path, note.text)
        })
        .collect();
    format!("The user reviewed the changes of the earlier task \"{title}\" in this project and wrote these notes. Read the files as they are now and act on every note. Change nothing the notes do not ask for. Then say in a line or two for each note what you did.\n\n{}", list.join("\n"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_note_names_its_line_or_where_it_was() {
        let note = |old, new| TaskNote { path: "a.rs".into(), old, new, line: "x".into(), text: "why?".into() };
        let brief = brief(&[note(Some(3), Some(4)), note(Some(9), None)], "T");
        assert!(brief.contains("a.rs, line 4\n"));
        assert!(brief.contains("(it was line 9)"));
    }
}
