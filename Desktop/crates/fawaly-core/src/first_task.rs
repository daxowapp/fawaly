//! A small real task that ends the setup: a worker makes a page in a practice folder and
//! the user opens it. Nothing else shows that the whole way through the team works.

use crate::bridge::Bridge;
use crate::engine::Engine;
use crate::log::TeamJobLog;
use crate::model::TeamJob;
use crate::team_work::DelegateRequest;
use crate::{Error, Result};
use std::path::PathBuf;

const SECONDS: u64 = 300;

pub struct Made {
    pub job: TeamJob,
    pub page: PathBuf,
}

/// Approved like any project of the user's, but it does not count as one.
pub fn folder(engine: &Engine) -> PathBuf {
    engine.home.join("Sudo Interns").join("First task")
}

fn brief(arabic: bool) -> String {
    let language = if arabic { "simple Egyptian Arabic, right to left" } else { "English" };
    format!("Make one file named index.html in this folder. If it is there already, replace it. It is a small, finished page that welcomes the user and says that their team of AI assistants works. Write it in {language}. Keep all styles inside the file, use no scripts and nothing from the internet, and stay under 120 lines. Change nothing else. Answer with one sentence that says what you made.")
}

pub fn run(bridge: &Bridge, arabic: bool) -> Result<Made> {
    let folder = folder(&bridge.engine);
    std::fs::create_dir_all(&folder)?;
    let project = bridge.engine.allow_workspace(&folder.to_string_lossy())?;
    let project_text = project.to_string_lossy().to_string();
    let brief = brief(arabic);
    let title = if arabic { "أول مهمة: صفحة ترحيب" } else { "First task: a welcome page" };
    let result = bridge.delegate(DelegateRequest { brief: &brief, cwd: Some(&project_text), timeout: Some(SECONDS), title: Some(title), by_user: true, ..Default::default() })?;
    if result.status != "completed" {
        return Err(Error::invalid(result.final_message));
    }
    let job = TeamJobLog::new(&bridge.engine.root).get(result.job_id)?.ok_or_else(|| Error::invalid("Unknown task."))?;
    let page = project.join("index.html");
    // A worker can say it is done without having made anything. And the app opens it, so
    // it has to be the page itself, not a link to something else.
    let made = job.changed_files.as_ref().is_some_and(|files| files.iter().any(|file| file == "index.html")) && std::fs::symlink_metadata(&page).is_ok_and(|info| info.is_file());
    if !made {
        return Err(Error::invalid("The worker answered but did not make the page. Try again."));
    }
    Ok(Made { job, page })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::Agent;
    use crate::testing::{answered, team, Harness};

    #[test]
    fn the_page_must_really_be_there() {
        let harness = Harness::new(team());
        let lazy = harness.with_worker(|_, _| answered(Ok("done")));
        assert!(run(&lazy, false).err().unwrap().to_string().contains("did not make the page"));
        let busy = harness.with_worker(|_, task| {
            std::fs::write(task.workspace.as_ref().unwrap().join("index.html"), "<h1>Hi</h1>").unwrap();
            answered(Ok("done"))
        });
        let made = run(&busy, true).unwrap();
        assert!(made.page.is_file() && made.job.by_user);
        assert_eq!(made.job.worker, Agent::Kimi);
    }
}
