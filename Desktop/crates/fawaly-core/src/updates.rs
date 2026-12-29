//! Whether there is a newer version of the app. It only looks: these packages are not
//! signed, so the app never downloads or installs one itself. The user gets it from the
//! official page.

use crate::http::{HttpRequest, Transport};
use crate::paths::write_atomic;
use crate::{Error, Result};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::time::Duration as StdDuration;

pub const FEED: &str = "https://raw.githubusercontent.com/daxowapp/fawaly/main/updates/desktop.json";
/// Where the button leads. The feed can name a version, and never another address.
pub const PAGE: &str = "https://daxow.com/fawaly";
const EVERY_HOURS: i64 = 6;

#[derive(Deserialize)]
struct Feed {
    version: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct UpdateState {
    /// A version newer than this one, if the last look found any.
    pub available: Option<String>,
    pub checked: Option<DateTime<Utc>>,
    /// The last look got no answer.
    pub unreachable: bool,
}

/// Three plain numbers, so that a feed can never put words on the user's screen.
fn numbers(version: &str) -> Option<[u32; 3]> {
    let parts: Vec<&str> = version.split('.').collect();
    if parts.len() != 3 || parts.iter().any(|part| part.is_empty() || part.len() > 5 || !part.bytes().all(|byte| byte.is_ascii_digit())) {
        return None;
    }
    let mut result = [0; 3];
    for (place, part) in result.iter_mut().zip(parts) {
        *place = part.parse().ok()?;
    }
    Some(result)
}

pub fn is_newer(offered: &str, current: &str) -> bool {
    matches!((numbers(offered), numbers(current)), (Some(offered), Some(current)) if offered > current)
}

fn look(transport: &Transport) -> Result<String> {
    let (body, status) = transport(HttpRequest::get(FEED, StdDuration::from_secs(20)))?;
    if status != 200 || body.len() > 4_096 {
        return Err(Error::invalid("The update list could not be read."));
    }
    let feed: Feed = serde_json::from_slice(&body)?;
    numbers(&feed.version).map(|_| feed.version).ok_or_else(|| Error::invalid("The update list could not be read."))
}

pub struct Updates {
    file: PathBuf,
    current: &'static str,
}

impl Updates {
    pub fn new(root: &Path) -> Self {
        Self { file: root.join("updates.json"), current: crate::VERSION }
    }

    /// What the last look found, as far as it is still news to this version.
    pub fn state(&self) -> UpdateState {
        let mut state: UpdateState = std::fs::read(&self.file).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default();
        state.available = state.available.filter(|version| is_newer(version, self.current));
        state
    }

    /// Looks a few times a day, or now when the user asks.
    pub fn check(&self, transport: &Transport, asked: bool, now: DateTime<Utc>) -> UpdateState {
        let mut state = self.state();
        let wait = if state.unreachable { 1 } else { EVERY_HOURS };
        let due = state.checked.is_none_or(|checked| checked > now || now - checked >= Duration::hours(wait));
        if !asked && !due {
            return state;
        }
        match look(transport) {
            Ok(version) => {
                state.available = Some(version).filter(|version| is_newer(version, self.current));
                state.unreachable = false;
            }
            Err(_) => state.unreachable = true,
        }
        state.checked = Some(now);
        // Without it the app only asks again sooner.
        if let Ok(data) = serde_json::to_vec(&state) {
            let _ = write_atomic(&self.file, &data);
        }
        state
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    fn answering(body: &'static str, status: u16, asked: Arc<AtomicUsize>) -> Transport {
        Arc::new(move |request| {
            assert_eq!(request.url, FEED);
            assert!(request.headers.is_empty(), "nothing about the user is sent");
            asked.fetch_add(1, Ordering::SeqCst);
            Ok((body.as_bytes().to_vec(), status))
        })
    }

    #[test]
    fn versions_are_compared_as_numbers() {
        assert!(is_newer("1.10.0", "1.9.9"));
        assert!(!is_newer("1.2.1", "1.2.1"));
        assert!(!is_newer("1.2.0", "1.2.1"));
        for odd in ["", "2", "2.0", "2.0.0-beta", "2.0.0 press here", "9.9.999999", "-1.0.0"] {
            assert!(!is_newer(odd, "1.0.0"), "{odd}");
        }
    }

    #[test]
    fn a_newer_version_is_kept_and_not_asked_about_again_at_once() {
        let root = tempfile::tempdir().unwrap();
        let updates = Updates { current: "1.2.1", ..Updates::new(root.path()) };
        let asked = Arc::new(AtomicUsize::new(0));
        let feed = answering(r#"{"version":"1.3.0"}"#, 200, asked.clone());
        let now = Utc::now();
        assert_eq!(updates.check(&feed, false, now).available.as_deref(), Some("1.3.0"));
        updates.check(&feed, false, now + Duration::hours(1));
        assert_eq!(asked.load(Ordering::SeqCst), 1);
        updates.check(&feed, true, now + Duration::hours(1));
        updates.check(&feed, false, now + Duration::hours(8));
        assert_eq!(asked.load(Ordering::SeqCst), 3);
        // Once it is installed, the same record is no news.
        assert_eq!(Updates { current: "1.3.0", ..Updates::new(root.path()) }.state().available, None);
    }

    #[test]
    fn no_answer_is_told_and_tried_again_sooner() {
        let root = tempfile::tempdir().unwrap();
        let updates = Updates { current: "1.2.1", ..Updates::new(root.path()) };
        let asked = Arc::new(AtomicUsize::new(0));
        let now = Utc::now();
        assert!(updates.check(&answering("gone", 404, asked.clone()), false, now).unreachable);
        assert!(updates.check(&answering(r#"{"version":"<b>9</b>"}"#, 200, asked.clone()), false, now + Duration::hours(2)).unreachable);
        assert_eq!(asked.load(Ordering::SeqCst), 2);
    }
}
