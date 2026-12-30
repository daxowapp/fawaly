//! Cross-platform core of Sudo Interns (الفواعلي) for Windows and Linux.
//! The macOS app remains native SwiftUI; this crate reimplements its contracts.

pub mod api_worker;
pub mod bridge;
pub mod changes;
pub mod checkpoints;
pub mod client_link;
pub mod codex_settings;
pub mod confine;
pub mod cooldown;
pub mod copy;
pub mod daily;
pub mod design;
pub mod engine;
pub mod error;
pub mod file_diff;
pub mod first_task;
pub mod gemini;
pub mod health;
pub mod hook_file;
pub mod hooks;
pub mod http;
pub mod installer;
pub mod log;
pub mod long_work;
pub mod long_work_runner;
pub mod mcp;
pub mod model;
pub mod native;
pub mod official_models;
pub mod openrouter;
pub mod paths;
pub mod plan_limits;
pub mod problem_report;
pub mod process;
pub mod runtime_updater;
pub mod secrets;
pub mod server_file;
pub mod settings_text;
pub mod signin;
pub mod skills;
pub mod store;
pub mod support;
pub mod task_notes;
pub mod system_state;
pub mod team_work;
#[cfg(test)]
mod testing;
pub mod updates;
pub mod week_report;
pub mod workspace;

pub use engine::Engine;
pub use error::{Error, Result};

pub const VERSION: &str = env!("CARGO_PKG_VERSION");
