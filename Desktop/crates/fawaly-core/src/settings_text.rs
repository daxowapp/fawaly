//! Settings files that belong to the user. Some editors allow comments and trailing commas
//! in theirs, so one value is changed and everything else stays where the user put it.

use crate::{paths, Error, Result};
use serde_json::{Map, Value};
use std::ops::Range;
use std::path::PathBuf;

/// A file of the user's. It is changed in place, keeps its permissions, and is left alone
/// when it cannot be read.
pub struct UserFile {
    pub path: PathBuf,
    unreadable: String,
}

const BOM: &[u8] = &[0xEF, 0xBB, 0xBF];

impl UserFile {
    /// Some people keep these files in a dotfiles folder and link to them.
    pub fn new(path: PathBuf, unreadable: impl Into<String>) -> Self {
        Self { path: dunce::canonicalize(&path).unwrap_or(path), unreadable: unreadable.into() }
    }

    pub fn unreadable(&self) -> Error {
        Error::invalid(self.unreadable.clone())
    }

    /// Empty for a file that is not there.
    pub fn text(&self) -> Result<String> {
        match std::fs::read(&self.path) {
            Ok(data) => String::from_utf8(data).map_err(|_| self.unreadable()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
            Err(_) => Err(self.unreadable()),
        }
    }

    pub fn read(&self) -> Result<Map<String, Value>> {
        let text = self.text()?;
        let text = text.trim_start_matches('\u{feff}');
        if text.trim().is_empty() {
            return Ok(Map::new());
        }
        serde_json::from_str(text).map_err(|_| self.unreadable())
    }

    pub fn write(&self, settings: &Map<String, Value>) -> Result<()> {
        self.write_text(&(serde_json::to_string_pretty(settings)? + "\n"))
    }

    pub fn write_text(&self, text: &str) -> Result<()> {
        let folder = self.path.parent().ok_or_else(|| self.unreadable())?;
        std::fs::create_dir_all(folder)?;
        let temporary = folder.join(format!(".settings-{}.tmp", uuid::Uuid::new_v4()));
        let outcome = (|| -> Result<()> {
            std::fs::write(&temporary, text)?;
            match std::fs::metadata(&self.path) {
                Ok(existing) => std::fs::set_permissions(&temporary, existing.permissions())?,
                Err(_) => paths::set_private(&temporary, false)?,
            }
            std::fs::rename(&temporary, &self.path)?;
            Ok(())
        })();
        if outcome.is_err() {
            let _ = std::fs::remove_file(&temporary);
        }
        outcome
    }
}

struct Malformed;
type Read<T> = std::result::Result<T, Malformed>;

struct Member {
    key: String,
    start: usize,
    value: Range<usize>,
    comma: Option<usize>,
}

#[derive(Clone)]
pub struct SettingsText {
    bytes: Vec<u8>,
}

fn is_space(byte: u8) -> bool {
    matches!(byte, b' ' | b'\t' | b'\n' | b'\r')
}

impl SettingsText {
    pub fn new(text: &str) -> Self {
        Self { bytes: text.as_bytes().to_vec() }
    }

    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.bytes).to_string()
    }

    /// The settings as a program reads them, or None when they are not valid.
    pub fn object(&self) -> Option<Map<String, Value>> {
        if self.skip_space(0).ok()? == self.bytes.len() {
            return Some(Map::new());
        }
        serde_json::from_slice(&self.plain().ok()?).ok()
    }

    /// Sets `name` inside the top-level object `section`, or takes it out when `value` is
    /// None. False when that could not be done without touching anything else.
    #[must_use]
    pub fn set(&mut self, section: &str, name: &str, value: Option<&Value>) -> bool {
        let Some(mut expected) = self.object() else { return false };
        let mut entries = match expected.get(section) {
            None => Map::new(),
            Some(Value::Object(entries)) => entries.clone(),
            Some(_) => return false,
        };
        match value {
            Some(value) => {
                entries.insert(name.to_string(), value.clone());
            }
            None if entries.shift_remove(name).is_none() => return true,
            None => {}
        }
        expected.insert(section.to_string(), Value::Object(entries));
        let mut changed = self.clone();
        // A file with something unexpected in it stays as it is.
        if !changed.change(section, name, value).unwrap_or(false) || changed.object() != Some(expected) {
            return false;
        }
        *self = changed;
        true
    }

    fn change(&mut self, section: &str, name: &str, value: Option<&Value>) -> Read<bool> {
        if self.skip_space(0)? == self.bytes.len() {
            self.bytes.extend_from_slice(b"{}\n");
        }
        let top = self.skip_space(0)?;
        // Programs differ on which copy of a repeated key counts, so such a file stays as it is.
        match self.members(top)?.iter().filter(|member| member.key == section).count() {
            0 => self.insert(section, &Value::Object(Map::new()), top, 1)?,
            1 => {}
            _ => return Ok(false),
        }
        let Some(object) = self.members(top)?.into_iter().find(|member| member.key == section).map(|member| member.value.start) else { return Ok(false) };
        let mut same: Vec<Member> = self.members(object)?.into_iter().filter(|member| member.key == name).collect();
        if same.len() > 1 {
            return Ok(false);
        }
        match (same.pop(), value) {
            (Some(old), Some(value)) => {
                self.bytes.splice(old.value, written(value, 2));
            }
            (Some(old), None) => self.remove(&old, object)?,
            (None, Some(value)) => self.insert(name, value, object, 2)?,
            (None, None) => {}
        }
        Ok(true)
    }

    fn insert(&mut self, key: &str, value: &Value, object: usize, depth: usize) -> Read<()> {
        let empty = self.members(object)?.is_empty();
        let mut line = format!("\n{}\"{key}\": ", "  ".repeat(depth)).into_bytes();
        line.extend(written(value, depth));
        if empty {
            line.extend(format!("\n{}", "  ".repeat(depth - 1)).into_bytes());
        } else {
            line.push(b',');
        }
        self.bytes.splice(object + 1..object + 1, line);
        Ok(())
    }

    fn remove(&mut self, member: &Member, object: usize) -> Read<()> {
        let mut start = member.start;
        while start > 0 && is_space(self.bytes[start - 1]) {
            start -= 1;
        }
        if let Some(comma) = member.comma {
            self.bytes.drain(start..=comma);
            return Ok(());
        }
        // The last one leaves the comma before it behind, which plain JSON does not allow.
        let before = self.members(object)?.into_iter().rfind(|other| other.value.end <= start).and_then(|other| other.comma);
        self.bytes.drain(start..member.value.end);
        if let Some(before) = before {
            self.bytes.remove(before);
        }
        Ok(())
    }

    fn skip_space(&self, from: usize) -> Read<usize> {
        let bytes = &self.bytes;
        let mut at = if from == 0 && bytes.starts_with(BOM) { BOM.len() } else { from };
        while at < bytes.len() {
            if is_space(bytes[at]) {
                at += 1;
                continue;
            }
            match (bytes[at], bytes.get(at + 1)) {
                (b'/', Some(b'/')) => {
                    while at < bytes.len() && bytes[at] != b'\n' {
                        at += 1;
                    }
                }
                (b'/', Some(b'*')) => {
                    let end = bytes[at + 2..].windows(2).position(|pair| pair == b"*/").ok_or(Malformed)?;
                    at += 2 + end + 2;
                }
                (b'/', Some(_)) => return Err(Malformed),
                _ => return Ok(at),
            }
        }
        Ok(at)
    }

    fn skip_string(&self, from: usize) -> Read<usize> {
        let mut at = from + 1;
        while at < self.bytes.len() && self.bytes[at] != b'"' {
            at += if self.bytes[at] == b'\\' { 2 } else { 1 };
        }
        if at < self.bytes.len() { Ok(at + 1) } else { Err(Malformed) }
    }

    fn skip_value(&self, from: usize) -> Read<usize> {
        let bytes = &self.bytes;
        match bytes.get(from).ok_or(Malformed)? {
            b'"' => return self.skip_string(from),
            b'{' | b'[' => {}
            _ => {
                let mut at = from;
                while at < bytes.len() && !is_space(bytes[at]) && !matches!(bytes[at], b',' | b'}' | b']' | b'/') {
                    at += 1;
                }
                return if at > from { Ok(at) } else { Err(Malformed) };
            }
        }
        let (mut at, mut depth) = (from, 0);
        loop {
            at = self.skip_space(at)?;
            match bytes.get(at).ok_or(Malformed)? {
                b'"' => at = self.skip_string(at)?,
                b'{' | b'[' => {
                    depth += 1;
                    at += 1;
                }
                b'}' | b']' => {
                    depth -= 1;
                    at += 1;
                    if depth == 0 {
                        return Ok(at);
                    }
                }
                _ => at += 1,
            }
        }
    }

    fn members(&self, object: usize) -> Read<Vec<Member>> {
        let bytes = &self.bytes;
        if bytes.get(object) != Some(&b'{') {
            return Err(Malformed);
        }
        let mut found = Vec::new();
        let mut at = self.skip_space(object + 1)?;
        while *bytes.get(at).ok_or(Malformed)? != b'}' {
            if bytes[at] != b'"' {
                return Err(Malformed);
            }
            let start = at;
            let named = self.skip_string(at)?;
            let key: String = serde_json::from_slice(&bytes[start..named]).map_err(|_| Malformed)?;
            at = self.skip_space(named)?;
            if bytes.get(at) != Some(&b':') {
                return Err(Malformed);
            }
            let value = self.skip_space(at + 1)?;
            let end = self.skip_value(value)?;
            at = self.skip_space(end)?;
            let comma = (bytes.get(at) == Some(&b',')).then_some(at);
            found.push(Member { key, start, value: value..end, comma });
            if comma.is_some() {
                at = self.skip_space(at + 1)?;
            }
        }
        Ok(found)
    }

    /// The same settings without comments and trailing commas.
    fn plain(&self) -> Read<Vec<u8>> {
        let mut result: Vec<u8> = Vec::new();
        let mut at = 0;
        loop {
            let next = self.skip_space(at)?;
            if next >= self.bytes.len() {
                return Ok(result);
            }
            // Two words that only a comment kept apart must not become one.
            if next > at && result.last().is_some_and(|last| !b",:{}[]\"".contains(last)) {
                result.push(b' ');
            }
            at = next;
            let end = if self.bytes[at] == b'"' { self.skip_string(at)? } else { at + 1 };
            if matches!(self.bytes[at], b'}' | b']') && result.last() == Some(&b',') {
                result.pop();
            }
            result.extend_from_slice(&self.bytes[at..end]);
            at = end;
        }
    }
}

fn written(value: &Value, depth: usize) -> Vec<u8> {
    let text = serde_json::to_string_pretty(value).unwrap_or_default();
    text.replace('\n', &format!("\n{}", "  ".repeat(depth))).into_bytes()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn one_value_changes_and_the_users_comments_stay() {
        let original = "// mine\n{\n  \"theme\": \"One Dark\", /* why */\n  \"context_servers\": {\n    // the one I need\n    \"other\": { \"command\": \"x // not a comment\", },\n  },\n}\n";
        let mut text = SettingsText::new(original);
        assert!(text.set("context_servers", "team", Some(&json!({"command": "a", "args": ["b"]}))));
        let object = text.object().unwrap();
        assert_eq!(object["context_servers"]["team"]["command"], "a");
        assert_eq!(object["context_servers"]["other"]["command"], "x // not a comment");
        for kept in ["// mine", "/* why */", "// the one I need"] {
            assert!(text.text().contains(kept), "{kept}");
        }
        assert!(text.set("context_servers", "team", Some(&json!({"command": "c"}))));
        assert_eq!(text.object().unwrap()["context_servers"]["team"], json!({"command": "c"}));
        assert!(text.set("context_servers", "team", None));
        assert_eq!(text.text(), original, "taking it out leaves the file as it was");
    }

    #[test]
    fn an_empty_or_new_file_gets_the_section() {
        for start in ["", "  \n", "{}", "\u{feff}{}", "{\"a\":1}"] {
            let mut text = SettingsText::new(start);
            assert!(text.set("mcpServers", "team", Some(&json!({"command": "a"}))), "{start:?}");
            assert_eq!(text.object().unwrap()["mcpServers"]["team"]["command"], "a");
        }
    }

    #[test]
    fn the_last_of_several_goes_without_a_stray_comma() {
        let mut text = SettingsText::new("{\"mcpServers\": {\"one\": {}, \"team\": {}}}");
        assert!(text.set("mcpServers", "team", None));
        assert_eq!(text.text(), "{\"mcpServers\": {\"one\": {}}}");
    }

    #[test]
    fn a_file_it_does_not_understand_stays_as_it_is() {
        for start in ["{", "[]", "{\"mcpServers\": []}", "{\"mcpServers\": {}, \"mcpServers\": {}}", "{\"mcpServers\": {\"team\": 1, \"team\": 2}}", "{\"a\": tr/**/ue}", "/* open"] {
            let mut text = SettingsText::new(start);
            assert!(!text.set("mcpServers", "team", Some(&json!({}))), "{start}");
            assert_eq!(text.text(), start);
        }
    }
}
