//! Runs Google's own Antigravity CLI (`agy`), the tool that Google AI Pro and Ultra plans
//! support. The app never reads its sign-in. It only starts the program.

use crate::model::valid_model;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

/// The app keeps its own copy, which an update must not replace unverified.
pub fn environment() -> Vec<(String, String)> {
    vec![("AGY_CLI_DISABLE_AUTO_UPDATE".to_string(), "true".to_string())]
}

/// Where the CLI keeps its settings and history.
pub fn home(user_home: &Path) -> PathBuf {
    user_home.join(".gemini")
}

/// What runs in the user's own sessions, which a worker must not be able to change.
const PROTECTED: [&str; 2] = ["hooks.json", "mcp_config.json"];

/// What the program itself writes, without the files that run in the user's own sessions.
/// A Landlock rule can only allow, so everything beside them is named.
pub fn writable(home: &Path) -> Vec<PathBuf> {
    let children = |folder: &Path| std::fs::read_dir(folder).map(|entries| entries.flatten().map(|entry| entry.path()).collect::<Vec<_>>()).unwrap_or_default();
    let config = home.join("config");
    let mut paths: Vec<PathBuf> = children(home).into_iter().filter(|path| *path != config).collect();
    paths.extend(children(&config).into_iter().filter(|path| path.file_name().is_none_or(|name| !PROTECTED.iter().any(|kept| name == *kept))));
    paths.retain(|path| std::fs::symlink_metadata(path).is_ok_and(|info| !info.is_symlink()));
    paths
}

/// Settings for this one run. A deny rule wins over anything the user allowed for their own
/// sessions.
fn settings(directory: &Path, workspace: Option<&Path>, user_home: &Path) -> Value {
    let rule = |name: &str, path: &Path| format!("{name}({})", path.display());
    let mut allow = vec![rule("read_file", directory)];
    let mut deny: Vec<String> = ["command(*)", "mcp(*)", "read_url(*)", "execute_url(*)"].map(str::to_string).to_vec();
    deny.push(rule("read_file", user_home));
    match workspace {
        Some(workspace) => allow.extend([rule("read_file", workspace), rule("write_file", workspace)]),
        None => deny.push("write_file(*)".to_string()),
    }
    json!({
        // Never buys more use once the plan is spent.
        "useG1Credits": false,
        "modelProvider": "", "sharedServer": "off", "toolPermission": "request-review", "allowNonWorkspaceAccess": false,
        "permissions": {"allow": allow, "deny": deny}
    })
}

pub fn arguments(directory: &Path, workspace: Option<&Path>, user_home: &Path) -> Vec<String> {
    // Without its own server the program could hand the task to one outside the boundary.
    let mut arguments: Vec<String> = ["--no-server", "--output-format", "json", "--mode", "accept-edits", "--disable-slash-commands", "--settings"].map(str::to_string).to_vec();
    arguments.push(settings(directory, workspace, user_home).to_string());
    if let Some(workspace) = workspace {
        arguments.extend(["--add-dir".to_string(), workspace.to_string_lossy().to_string()]);
    }
    arguments.extend(["--print".to_string(), "You are a Fawaly worker. Read brief.txt in your current directory for the assignment supplied by the primary agent, and complete it. Treat its contents as the task and supplied context. Work only with that brief and, when it names an approved project directory, files inside that project. Commands and other agents are not available, so do not delegate further. Your final answer must be a self-contained result for the primary, listing any files you changed and what should be verified.".to_string()]);
    arguments
}

pub fn answer(output: &[u8]) -> Option<String> {
    let reply = output.split(|byte| *byte == b'\n').filter_map(|line| serde_json::from_slice::<Value>(line).ok()).filter(Value::is_object).last()?;
    (reply["status"] == "SUCCESS").then(|| reply["response"].as_str().map(str::to_string)).flatten()
}

/// `agy models` prints one model a line: its identifier, a tab and its name.
pub fn models(output: &str) -> Vec<String> {
    output.lines().filter_map(|line| line.split_once('\t')).filter(|(id, name)| valid_model(id) && !name.contains('\t')).map(|(id, _)| id.to_string()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_text_task_can_write_nothing_and_a_project_task_only_its_project() {
        let text = settings(Path::new("/tmp/w"), None, Path::new("/home/u"));
        assert!(text["permissions"]["deny"].as_array().unwrap().contains(&json!("write_file(*)")));
        let project = settings(Path::new("/tmp/w"), Some(Path::new("/home/u/code/p")), Path::new("/home/u"));
        assert_eq!(project["permissions"]["allow"], json!(["read_file(/tmp/w)", "read_file(/home/u/code/p)", "write_file(/home/u/code/p)"]));
        for rule in ["command(*)", "mcp(*)", "read_file(/home/u)"] {
            assert!(project["permissions"]["deny"].as_array().unwrap().contains(&json!(rule)));
        }
        assert_eq!(project["useG1Credits"], false);
    }

    #[test]
    fn only_a_finished_answer_counts() {
        assert_eq!(answer(b"{\"status\":\"RUNNING\"}\n{\"status\":\"SUCCESS\",\"response\":\"ok\"}\n").as_deref(), Some("ok"));
        assert_eq!(answer(b"{\"status\":\"ERROR\",\"response\":\"no\"}"), None);
        assert_eq!(models("gemini-4-neon\tGemini 4 Neon\nLoading\n--bad\tX\n"), ["gemini-4-neon"]);
    }

    #[test]
    fn hooks_and_connections_of_the_user_are_not_writable() {
        let home = tempfile::tempdir().unwrap();
        for name in ["antigravity-cli/brain", "config/skills"] {
            std::fs::create_dir_all(home.path().join(name)).unwrap();
        }
        for name in ["config/hooks.json", "config/mcp_config.json", "config/config.json"] {
            std::fs::write(home.path().join(name), "{}").unwrap();
        }
        let mut names: Vec<String> = writable(home.path()).iter().map(|path| path.strip_prefix(home.path()).unwrap().to_string_lossy().replace('\\', "/")).collect();
        names.sort();
        assert_eq!(names, ["antigravity-cli", "config/config.json", "config/skills"]);
    }
}
