//! Models offered by the app's own sign-in to an official tool.

use crate::engine::Engine;
use crate::error::Result;
use crate::model::{valid_model, Agent};
use crate::process;
use crate::signin::NativeSignIn;
use crate::store::{ApiAssistant, ApiAssistantStore};
use crate::{gemini, Error};
use serde_json::Value;
use std::collections::HashSet;
use std::io::Read;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

const LONGEST_CACHE: u64 = 4_000_000;

/// Parses Codex's model cache. Hidden, malformed and duplicate entries are dropped.
fn codex(data: &[u8]) -> Vec<String> {
    let body: Value = serde_json::from_slice(data).unwrap_or_default();
    let mut seen = HashSet::new();
    let listed = body["models"].as_array().into_iter().flatten().filter(|model| model["visibility"] == "list");
    listed.filter_map(|model| model["slug"].as_str()).filter(|slug| valid_model(slug) && seen.insert(slug.to_string())).map(str::to_string).collect()
}

/// Codex refreshes this list whenever it runs with the app's sign-in. The user's own
/// `~/.codex` is never read.
fn codex_cache(engine: &Engine) -> Vec<String> {
    let file = engine.auth_dir(Agent::Codex).join("models_cache.json");
    if !file.symlink_metadata().is_ok_and(|info| info.is_file() && info.len() <= LONGEST_CACHE) {
        return Vec::new();
    }
    let mut data = Vec::new();
    match std::fs::File::open(&file).and_then(|opened| opened.take(LONGEST_CACHE).read_to_end(&mut data)) {
        Ok(_) => codex(&data),
        Err(_) => Vec::new(),
    }
}

fn kimi(output: &str) -> Vec<String> {
    let body: Value = output.find('{').and_then(|start| serde_json::from_str(&output[start..]).ok()).unwrap_or_default();
    body["models"].as_object().into_iter().flat_map(|models| models.keys()).filter(|name| valid_model(name)).cloned().collect()
}

/// The choices for an assistant that runs on an official tool. Empty where the tool has no
/// list yet, and then its own default stays in use.
pub fn list(engine: &Engine, agent: Agent) -> Result<Vec<String>> {
    match agent {
        Agent::Codex => Ok(codex_cache(engine)),
        // Claude Code's documented short names, which follow its newest models.
        Agent::Claude => Ok(["fable", "opus", "sonnet"].map(str::to_string).to_vec()),
        Agent::Kimi | Agent::Gemini => {
            let mut command = NativeSignIn::new(engine.clone()).command(agent, false, "global")?;
            if agent == Agent::Gemini {
                command.arguments = vec!["models".to_string()];
            }
            let reply = process::run_login(&command, Duration::from_secs(30), &AtomicBool::new(false), &|_| {})?;
            Ok(if agent == Agent::Gemini { gemini::models(&reply.output) } else { kimi(&reply.output) })
        }
        _ if ApiAssistantStore::new(&engine.root).load(agent)?.is_some_and(|saved| saved.subscription) => Ok(ApiAssistant::plan_models(agent).iter().map(ToString::to_string).collect()),
        _ => Err(Error::invalid("Configure API assistants from the app's API services section.")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_models_the_tool_shows_are_offered() {
        let cache = br#"{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-b","visibility":"hide"},{"slug":"gpt-a","visibility":"list"},{"slug":"--bad","visibility":"list"},{"visibility":"list"},7]}"#;
        assert_eq!(codex(cache), ["gpt-a"]);
        assert!(codex(b"not json").is_empty());
        assert_eq!(kimi("notice\n{\"providers\":{},\"models\":{\"kimi/a\":{},\"bad name\":{}}}"), ["kimi/a"]);
        assert!(kimi("").is_empty());
    }
}
