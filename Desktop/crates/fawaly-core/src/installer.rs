use crate::engine::Engine;
use crate::model::Agent;
use crate::process::{self, LoginCommand};
use crate::{gemini, paths, runtime_updater, Error, Result};
use serde::Deserialize;
use sha2::{Digest, Sha256, Sha512};
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// What `verify` says about a copy that does not run here.
pub const DOES_NOT_START: &str = "The downloaded service could not be verified or prepared.";
const DOWNLOAD_LIMIT: u64 = 400_000_000;
const EXTRACT_LIMIT: u64 = 1_500_000_000;
/// Google's own update service for the Antigravity CLI.
const GEMINI_HOST: &str = "antigravity-cli-auto-updater-974169037036.us-central1.run.app";
const GEMINI_FILES: &str = "https://storage.googleapis.com/antigravity-public/antigravity-cli/";
const ALLOWED_HOSTS: [&str; 7] =
    ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com", "downloads.claude.ai", GEMINI_HOST, "storage.googleapis.com"];
const CLAUDE_BASE: &str = "https://downloads.claude.ai/claude-code-releases";

pub struct Platform {
    pub codex: &'static str,
    pub claude: String,
    pub kimi: &'static str,
    /// None where the system lacks the libc that the program needs.
    pub gemini: Option<&'static str>,
}

/// The loader named near the start of a program shows which libc the system runs on.
fn names_musl_loader(program: impl Read) -> bool {
    let mut header = Vec::new();
    program.take(4096).read_to_end(&mut header).is_ok() && header.windows(9).any(|bytes| bytes == b"/ld-musl-")
}

/// The loader file alone proves nothing: glibc systems get it from the optional musl package.
fn system_uses_musl() -> bool {
    File::open("/bin/sh").is_ok_and(names_musl_loader)
}

/// Returns None on a combination the official runtimes do not ship for.
pub fn platform() -> Option<Platform> {
    let musl = cfg!(target_os = "linux") && system_uses_musl();
    let (codex, claude, kimi) = match (std::env::consts::OS, std::env::consts::ARCH) {
        ("linux", "x86_64") => ("x86_64-unknown-linux-musl", "linux-x64", "linux-x64"),
        ("linux", "aarch64") => ("aarch64-unknown-linux-musl", "linux-arm64", "linux-arm64"),
        ("windows", "x86_64") => ("x86_64-pc-windows-msvc", "win32-x64", "win32-x64"),
        ("windows", "aarch64") => ("aarch64-pc-windows-msvc", "win32-arm64", "win32-arm64"),
        ("macos", "aarch64") => ("aarch64-apple-darwin", "darwin-arm64", "darwin-arm64"),
        ("macos", "x86_64") => ("x86_64-apple-darwin", "darwin-x64", "darwin-x64"),
        _ => return None,
    };
    let claude = if musl { format!("{claude}-musl") } else { claude.to_string() };
    let gemini = match (std::env::consts::OS, std::env::consts::ARCH) {
        ("linux", "x86_64") => "linux_amd64",
        ("linux", _) => "linux_arm64",
        ("windows", "x86_64") => "windows_amd64",
        ("windows", _) => "windows_arm64",
        (_, "aarch64") => "darwin_arm64",
        _ => "darwin_amd64",
    };
    Some(Platform { codex, claude, kimi, gemini: Some(gemini).filter(|_| !musl) })
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    browser_download_url: String,
    digest: Option<String>,
    size: u64,
}

#[derive(Deserialize)]
struct Release {
    assets: Vec<Asset>,
    #[serde(default)]
    draft: bool,
    #[serde(default)]
    prerelease: bool,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Releases {
    Many(Vec<Release>),
    One(Release),
}

#[derive(Deserialize)]
struct GeminiManifest {
    version: String,
    url: String,
    sha512: String,
}

/// The release a publisher offers for this computer now.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Offer {
    url: String,
    size: Option<u64>,
    /// In hexadecimal: SHA-256, or SHA-512 where the publisher gives that one.
    pub checksum: String,
    kind: Kind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Program,
    Zip,
    TarGz,
}

#[derive(Deserialize)]
struct ClaudePlatform {
    checksum: String,
    size: u64,
}

#[derive(Deserialize)]
struct ClaudeManifest {
    platforms: std::collections::HashMap<String, ClaudePlatform>,
}

fn unavailable() -> Error {
    Error::invalid("The official download service is unavailable. Please retry.")
}

fn host_allowed(url: &str) -> bool {
    url::Url::parse(url).is_ok_and(|parsed| parsed.scheme() == "https" && parsed.host_str().is_some_and(|host| ALLOWED_HOSTS.contains(&host)))
}

/// Why a download could not start.
#[derive(Debug)]
enum Refusal {
    /// The network or the service failed in a way that often passes by itself.
    Passing,
    Final(Error),
}

fn refusal(host: Option<&str>, status: u16) -> Refusal {
    match status {
        // GitHub answers a limited number of requests an hour from one network.
        403 | 429 if host == Some("api.github.com") => Refusal::Final(Error::invalid("GitHub is limiting downloads from your network for now. Try again in an hour.")),
        408 | 429 | 500..=599 => Refusal::Passing,
        _ => Refusal::Final(unavailable()),
    }
}

/// Tries again when the connection drops, so one bad moment does not stop the setup.
fn open(url: &str, timeout: Duration) -> Result<ureq::http::Response<ureq::Body>> {
    for pause in [1, 3, 0] {
        match open_once(url, timeout) {
            Ok(response) => return Ok(response),
            Err(Refusal::Final(error)) => return Err(error),
            Err(Refusal::Passing) => std::thread::sleep(Duration::from_secs(pause)),
        }
    }
    Err(unavailable())
}

/// Follows redirects by hand, so every hop stays on an official host.
fn open_once(url: &str, timeout: Duration) -> std::result::Result<ureq::http::Response<ureq::Body>, Refusal> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .max_redirects(0)
        .max_redirects_will_error(false)
        .http_status_as_error(false)
        .timeout_global(Some(timeout))
        .user_agent("SudoInterns-Desktop")
        .build()
        .into();
    let mut current = url.to_string();
    for _ in 0..6 {
        if !host_allowed(&current) {
            return Err(Refusal::Final(Error::invalid("The official service download could not be verified.")));
        }
        let response = agent.get(&current).header("Accept", "*/*").call().map_err(|_| Refusal::Passing)?;
        let status = response.status().as_u16();
        if (300..400).contains(&status) {
            current = response.headers().get("location").and_then(|value| value.to_str().ok()).ok_or_else(|| Refusal::Final(unavailable()))?.to_string();
            continue;
        }
        if !(200..300).contains(&status) {
            return Err(refusal(url::Url::parse(&current).ok().as_ref().and_then(url::Url::host_str), status));
        }
        return Ok(response);
    }
    Err(Refusal::Final(unavailable()))
}

fn metadata(url: &str, limit: u64) -> Result<Vec<u8>> {
    open(url, Duration::from_secs(30))?.body_mut().with_config().limit(limit).read_to_vec().map_err(|_| Error::invalid("Official service metadata exceeded its size limit."))
}

enum Digester {
    Short(Sha256),
    Long(Box<Sha512>),
}

impl Digester {
    /// None unless the checksum has the length and the letters of one.
    fn matching(checksum: &str) -> Option<Self> {
        if !checksum.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return None;
        }
        match checksum.len() {
            64 => Some(Self::Short(Sha256::new())),
            128 => Some(Self::Long(Box::new(Sha512::new()))),
            _ => None,
        }
    }

    fn update(&mut self, bytes: &[u8]) {
        match self {
            Self::Short(hash) => hash.update(bytes),
            Self::Long(hash) => hash.update(bytes),
        }
    }

    fn finish(self) -> String {
        match self {
            Self::Short(hash) => hex::encode(hash.finalize()),
            Self::Long(hash) => hex::encode(hash.finalize()),
        }
    }
}

fn download(offer: &Offer, destination: &Path, cancel: &AtomicBool) -> Result<()> {
    let incomplete = || Error::invalid("The official service manifest is incomplete.");
    if offer.size.is_some_and(|size| size == 0 || size > DOWNLOAD_LIMIT) {
        return Err(incomplete());
    }
    let mut hash = Digester::matching(&offer.checksum).ok_or_else(incomplete)?;
    let mut response = open(&offer.url, Duration::from_secs(900))?;
    let mut reader = response.body_mut().with_config().limit(DOWNLOAD_LIMIT + 1).reader();
    let mut file = File::create_new(destination)?;
    let mut total = 0_u64;
    let mut buffer = vec![0_u8; 1 << 20];
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(Error::Cancelled);
        }
        let count = reader.read(&mut buffer).map_err(|_| unavailable())?;
        if count == 0 {
            break;
        }
        total += count as u64;
        if total > DOWNLOAD_LIMIT {
            return Err(incomplete());
        }
        hash.update(&buffer[..count]);
        file.write_all(&buffer[..count])?;
    }
    if offer.size.is_some_and(|size| total != size) || !hash.finish().eq_ignore_ascii_case(&offer.checksum) {
        return Err(Error::invalid("The download did not pass its integrity check. Please retry."));
    }
    Ok(())
}

fn safe_relative(path: &Path) -> bool {
    path.components().all(|component| matches!(component, Component::Normal(_) | Component::CurDir))
}

fn write_entry(target: &Path, source: &mut impl Read, budget: &mut u64) -> Result<()> {
    if let Some(parent) = target.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let mut file = File::create_new(target)?;
    let copied = std::io::copy(&mut source.take(*budget + 1), &mut file)?;
    if copied > *budget {
        return Err(Error::invalid("The service archive is larger than expected."));
    }
    *budget -= copied;
    paths::set_executable(target)
}

/// Optional Codex voice libraries are skipped; workers never use them.
fn skipped(path: &Path) -> bool {
    path.to_string_lossy().replace('\\', "/").starts_with("codex-resources/voice/")
}

pub fn extract_zip(archive: &Path, destination: &Path) -> Result<()> {
    let invalid = || Error::invalid("The service archive has an unexpected layout.");
    let mut zip = zip::ZipArchive::new(File::open(archive)?).map_err(|_| invalid())?;
    let mut budget = EXTRACT_LIMIT;
    for index in 0..zip.len() {
        let mut entry = zip.by_index(index).map_err(|_| invalid())?;
        let relative = entry.enclosed_name().ok_or_else(invalid)?;
        if skipped(&relative) || entry.is_dir() {
            continue;
        }
        if entry.is_symlink() || !safe_relative(&relative) {
            return Err(invalid());
        }
        write_entry(&destination.join(relative), &mut entry, &mut budget)?;
    }
    Ok(())
}

pub fn extract_tar_gz(archive: &Path, destination: &Path) -> Result<()> {
    let invalid = || Error::invalid("The service archive has an unexpected layout.");
    let mut tar = tar::Archive::new(flate2::read::GzDecoder::new(File::open(archive)?));
    let mut budget = EXTRACT_LIMIT;
    for entry in tar.entries().map_err(|_| invalid())? {
        let mut entry = entry.map_err(|_| invalid())?;
        let kind = entry.header().entry_type();
        let relative = entry.path().map_err(|_| invalid())?.into_owned();
        if !safe_relative(&relative) || relative.is_absolute() {
            return Err(invalid());
        }
        if kind.is_dir() || skipped(&relative) {
            continue;
        }
        if !kind.is_file() {
            return Err(invalid());
        }
        write_entry(&destination.join(relative), &mut entry, &mut budget)?;
    }
    Ok(())
}

/// Archives name the binary in a way of their own; the runtime needs its plain name.
fn normalize_entry(staging: &Path, agent: Agent) -> Result<()> {
    let plain = paths::exe_name(agent.command());
    if staging.join(&plain).is_file() || staging.join("bin").join(&plain).is_file() {
        return Ok(());
    }
    let platform = platform().ok_or_else(|| Error::invalid("This service is unavailable for this computer."))?;
    let given = match agent {
        Agent::Gemini => "antigravity".to_string(),
        Agent::Kimi => format!("kimi-{}", platform.kimi),
        _ => format!("codex-{}", platform.codex),
    };
    let given = staging.join(paths::exe_name(&given));
    if given.is_file() {
        std::fs::rename(given, staging.join(&plain))?;
        return Ok(());
    }
    Err(Error::invalid("The service archive has an unexpected layout."))
}

/// The newest finished release in GitHub's answer that has the tool. One that has it in
/// a form that cannot be verified is refused, not skipped for an older one.
fn release(data: &[u8], repository: &str, name: &str) -> Result<Option<Asset>> {
    let releases = match serde_json::from_slice(data).map_err(|_| unavailable())? {
        Releases::Many(releases) => releases,
        Releases::One(release) => vec![release],
    };
    let Some(asset) = releases.into_iter().filter(|release| !release.draft && !release.prerelease).find_map(|release| release.assets.into_iter().find(|asset| asset.name == name)) else {
        return Ok(None);
    };
    let prefix = format!("https://github.com/{repository}/releases/download/");
    if asset.browser_download_url.starts_with(&prefix) && asset.size <= DOWNLOAD_LIMIT && asset.digest.as_deref().is_some_and(|digest| digest.starts_with("sha256:")) {
        Ok(Some(asset))
    } else {
        Err(Error::invalid("The official service download could not be verified."))
    }
}

/// The latest release can be another product of the same publisher, so the ones before
/// it are read too.
fn github_asset(repository: &str, name: &str) -> Result<Asset> {
    let pages = std::iter::once("/latest".to_string()).chain((1..=5).map(|page| format!("?per_page=10&page={page}")));
    for page in pages {
        let data = metadata(&format!("https://api.github.com/repos/{repository}/releases{page}"), 4 * 1024 * 1024)?;
        if let Some(asset) = release(&data, repository, name)? {
            return Ok(asset);
        }
    }
    Err(Error::invalid("The official service download could not be verified."))
}

fn gemini_offer(data: &[u8], windows: bool) -> Result<Offer> {
    let manifest: GeminiManifest = serde_json::from_slice(data).map_err(|_| unavailable())?;
    let kind = if windows { Kind::Program } else { Kind::TarGz };
    let suffix = if windows { ".exe" } else { ".tar.gz" };
    if manifest.version.is_empty() || !manifest.url.starts_with(GEMINI_FILES) || !manifest.url.ends_with(suffix) || manifest.sha512.len() != 128 {
        return Err(Error::invalid("The official service download could not be verified."));
    }
    Ok(Offer { url: manifest.url, size: None, checksum: manifest.sha512, kind })
}

pub fn offer(agent: Agent) -> Result<Offer> {
    let missing = || Error::invalid("This service is unavailable for this computer.");
    let platform = platform().ok_or_else(missing)?;
    let windows = cfg!(windows);
    match agent {
        Agent::Codex | Agent::Kimi => {
            let (repository, name) = if agent == Agent::Codex {
                ("openai/codex", format!("codex-{}{}", platform.codex, if windows { ".exe.zip" } else { ".tar.gz" }))
            } else {
                ("MoonshotAI/kimi-code", format!("kimi-code-{}{}", platform.kimi, if windows { ".zip" } else { ".tar.gz" }))
            };
            let asset = github_asset(repository, &name)?;
            let checksum = asset.digest.as_deref().unwrap_or_default().trim_start_matches("sha256:").to_string();
            Ok(Offer { url: asset.browser_download_url, size: Some(asset.size), checksum, kind: if windows { Kind::Zip } else { Kind::TarGz } })
        }
        Agent::Claude => {
            let version = String::from_utf8(metadata(&format!("{CLAUDE_BASE}/stable"), 128)?).map_err(|_| unavailable())?;
            let version = version.trim();
            let parts: Vec<&str> = version.split('.').collect();
            if parts.len() != 3 || !parts.iter().all(|part| !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit())) {
                return Err(Error::invalid("The official Claude Code version could not be read."));
            }
            let data = metadata(&format!("{CLAUDE_BASE}/{version}/manifest.json"), 512 * 1024)?;
            let manifest: ClaudeManifest = serde_json::from_slice(&data).map_err(|_| unavailable())?;
            let entry = manifest.platforms.get(&platform.claude).ok_or_else(|| Error::invalid("Claude Code is unavailable for this computer."))?;
            Ok(Offer {
                url: format!("{CLAUDE_BASE}/{version}/{}/{}", platform.claude, paths::exe_name("claude")),
                size: Some(entry.size),
                checksum: entry.checksum.clone(),
                kind: Kind::Program,
            })
        }
        Agent::Gemini => {
            let name = platform.gemini.ok_or_else(missing)?;
            gemini_offer(&metadata(&format!("https://{GEMINI_HOST}/manifests/{name}.json"), 64 * 1024)?, windows)
        }
        _ => Err(Error::invalid("This service does not install a native CLI.")),
    }
}

fn fetch_into(agent: Agent, offer: &Offer, staging: &Path, cancel: &AtomicBool) -> Result<()> {
    if offer.kind == Kind::Program {
        let destination = staging.join(paths::exe_name(agent.command()));
        download(offer, &destination, cancel)?;
        return paths::set_executable(&destination);
    }
    let archive = staging.join(".download");
    download(offer, &archive, cancel)?;
    if offer.kind == Kind::Zip {
        extract_zip(&archive, staging)?;
    } else {
        extract_tar_gz(&archive, staging)?;
    }
    retry_while_denied(|| std::fs::remove_file(&archive), Duration::from_millis(250))?;
    normalize_entry(staging, agent)
}

fn verify(engine: &Engine, executable: &Path, directory: &Path) -> Result<()> {
    let never = AtomicBool::new(false);
    let reply = process::run_login(
        &LoginCommand {
            executable: executable.to_path_buf(),
            arguments: vec!["--version".to_string()],
            // Kept from updating itself, so that this app verifies every copy it runs.
            environment: process::base_environment(&engine.home).into_iter().chain(gemini::environment()).collect(),
            directory: directory.to_path_buf(),
            input: None,
            finished: None,
        },
        Duration::from_secs(60),
        &never,
        &|_| {},
    )?;
    if reply.exit_code == 0 && !(reply.output.trim().is_empty() && reply.error_output.trim().is_empty()) {
        Ok(())
    } else {
        Err(Error::invalid(DOES_NOT_START))
    }
}

fn find_entry(directory: &Path, agent: Agent) -> Option<PathBuf> {
    let name = paths::exe_name(agent.command());
    [directory.join(&name), directory.join("bin").join(&name)].into_iter().find(|path| path.is_file())
}

/// Windows antivirus can hold a new executable open for a moment after it runs.
pub(crate) fn retry_while_denied<T>(mut action: impl FnMut() -> std::io::Result<T>, pause: Duration) -> std::io::Result<T> {
    let mut attempts = 0;
    loop {
        match action() {
            Err(error) if error.kind() == std::io::ErrorKind::PermissionDenied && attempts < 40 => {
                attempts += 1;
                std::thread::sleep(pause);
            }
            other => return other,
        }
    }
}

/// Whether the installed CLI starts. One that hangs or fails is as good as missing.
pub fn works(engine: &Engine, agent: Agent) -> bool {
    engine.executable(agent).is_some_and(|executable| verify(engine, &executable, &engine.root).is_ok())
}

/// Installs under the user's data folder. A copy already there that no longer
/// starts is replaced once a new one is ready. No administrator rights are involved.
pub fn install(engine: &Engine, agent: Agent, cancel: &AtomicBool) -> Result<PathBuf> {
    let runtimes = engine.root.join("runtimes");
    paths::ensure_private_dir(&runtimes)?;
    if let Some(existing) = find_entry(&engine.runtime_dir(agent), agent) {
        if verify(engine, &existing, &runtimes).is_ok() {
            return Ok(existing);
        }
    }
    let offer = offer(agent)?;
    let staged = stage(engine, agent, &offer, cancel)?;
    let program = staged.put_in_place(engine, agent)?;
    runtime_updater::note_installed(&engine.root, agent, &offer.checksum);
    Ok(program)
}

/// A verified copy in a folder of its own, which goes away unless it is put in place.
pub struct Staged(PathBuf);

impl Drop for Staged {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

pub fn stage(engine: &Engine, agent: Agent, offer: &Offer, cancel: &AtomicBool) -> Result<Staged> {
    let runtimes = engine.root.join("runtimes");
    paths::ensure_private_dir(&runtimes)?;
    let staged = Staged(runtimes.join(format!(".install-{}", uuid::Uuid::new_v4())));
    paths::ensure_private_dir(&staged.0)?;
    fetch_into(agent, offer, &staged.0, cancel)?;
    let candidate = find_entry(&staged.0, agent).ok_or_else(|| Error::invalid("The service could not be located after preparation."))?;
    verify(engine, &candidate, &staged.0)?;
    if cancel.load(Ordering::Relaxed) {
        return Err(Error::Cancelled);
    }
    Ok(staged)
}

impl Staged {
    /// The copy before it stays until the new one is in its place, and comes back if that fails.
    pub fn put_in_place(self, engine: &Engine, agent: Agent) -> Result<PathBuf> {
        let target = engine.runtime_dir(agent);
        let old = engine.root.join("runtimes").join(format!(".old-{}", uuid::Uuid::new_v4()));
        let replaced = target.exists();
        if replaced {
            retry_while_denied(|| std::fs::rename(&target, &old), Duration::from_millis(250))?;
        }
        if let Err(error) = retry_while_denied(|| std::fs::rename(&self.0, &target), Duration::from_millis(250)) {
            if replaced {
                let _ = std::fs::rename(&old, &target);
            }
            return Err(error.into());
        }
        let _ = std::fs::remove_dir_all(&old);
        find_entry(&target, agent).ok_or_else(|| Error::invalid("The service could not be located after preparation."))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_briefly_locked_file_is_retried_but_other_errors_are_not() {
        let mut calls = 0;
        let outcome = retry_while_denied(
            || {
                calls += 1;
                if calls < 3 {
                    Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied))
                } else {
                    Ok(calls)
                }
            },
            Duration::ZERO,
        );
        assert_eq!(outcome.unwrap(), 3);
        let mut calls = 0;
        let outcome: std::io::Result<()> = retry_while_denied(
            || {
                calls += 1;
                Err(std::io::Error::from(std::io::ErrorKind::NotFound))
            },
            Duration::ZERO,
        );
        assert!(outcome.is_err());
        assert_eq!(calls, 1);
    }

    #[test]
    fn only_a_program_using_the_musl_loader_counts_as_musl() {
        let program = |interpreter: &str| [&b"\x7fELF"[..], &[0_u8; 600], interpreter.as_bytes(), &[0_u8; 600]].concat();
        assert!(names_musl_loader(program("/lib/ld-musl-x86_64.so.1").as_slice()));
        assert!(names_musl_loader(program("/lib/ld-musl-aarch64.so.1").as_slice()));
        assert!(!names_musl_loader(program("/lib64/ld-linux-x86-64.so.2").as_slice()));
        assert!(!names_musl_loader(program("/lib/ld-linux-aarch64.so.1").as_slice()));
        assert!(!names_musl_loader(&b""[..]));
    }

    #[test]
    fn a_passing_failure_is_tried_again_and_a_limit_is_named() {
        assert!(matches!(refusal(Some("github.com"), 503), Refusal::Passing));
        assert!(matches!(refusal(Some("downloads.claude.ai"), 429), Refusal::Passing));
        let said = |host, status| match refusal(Some(host), status) {
            Refusal::Final(error) => error.to_string(),
            Refusal::Passing => String::new(),
        };
        assert!(said("api.github.com", 403).contains("Try again in an hour"));
        assert!(said("api.github.com", 429).contains("Try again in an hour"));
        assert_eq!(said("github.com", 404), unavailable().to_string());
    }

    #[test]
    fn download_hosts_are_limited() {
        assert!(host_allowed("https://github.com/openai/codex/releases/download/x"));
        assert!(!host_allowed("http://github.com/x"));
        assert!(!host_allowed("https://example.com/x"));
    }

    #[test]
    fn tar_entries_cannot_escape_the_install_folder() {
        let folder = tempfile::tempdir().unwrap();
        let archive_path = folder.path().join("a.tar.gz");
        let file = File::create(&archive_path).unwrap();
        let mut builder = tar::Builder::new(flate2::write::GzEncoder::new(file, flate2::Compression::fast()));
        let mut header = tar::Header::new_gnu();
        header.as_old_mut().name[..7].copy_from_slice(b"../evil");
        header.set_size(1);
        header.set_entry_type(tar::EntryType::Regular);
        header.set_cksum();
        builder.append(&header, &b"x"[..]).unwrap();
        builder.into_inner().unwrap().finish().unwrap();
        let destination = folder.path().join("out");
        std::fs::create_dir_all(&destination).unwrap();
        assert!(extract_tar_gz(&archive_path, &destination).is_err());
        assert!(!folder.path().join("evil").exists());
    }

    #[test]
    fn tar_links_are_refused() {
        let folder = tempfile::tempdir().unwrap();
        let archive_path = folder.path().join("a.tar.gz");
        let file = File::create(&archive_path).unwrap();
        let mut builder = tar::Builder::new(flate2::write::GzEncoder::new(file, flate2::Compression::fast()));
        let mut header = tar::Header::new_gnu();
        header.set_size(0);
        header.set_entry_type(tar::EntryType::Symlink);
        builder.append_link(&mut header, "link", "/etc/passwd").unwrap();
        builder.into_inner().unwrap().finish().unwrap();
        let destination = folder.path().join("out");
        std::fs::create_dir_all(&destination).unwrap();
        assert!(extract_tar_gz(&archive_path, &destination).is_err());
    }

    #[test]
    fn binaries_get_the_name_of_their_command() {
        let platform = platform().unwrap();
        for (agent, given, wanted) in [(Agent::Codex, format!("codex-{}", platform.codex), "codex"), (Agent::Gemini, "antigravity".to_string(), "agy")] {
            let folder = tempfile::tempdir().unwrap();
            std::fs::write(folder.path().join(paths::exe_name(&given)), "x").unwrap();
            normalize_entry(folder.path(), agent).unwrap();
            assert!(folder.path().join(paths::exe_name(wanted)).is_file());
        }
    }

    #[test]
    fn a_wrong_checksum_or_size_is_refused_before_any_request() {
        let folder = tempfile::tempdir().unwrap();
        let never = AtomicBool::new(false);
        let offer = |size, checksum: &str| Offer { url: "https://github.com/x".into(), size, checksum: checksum.into(), kind: Kind::Program };
        for bad in [offer(Some(10), "short"), offer(None, &"z".repeat(64)), offer(Some(0), &"a".repeat(64))] {
            assert_eq!(download(&bad, &folder.path().join("f"), &never).unwrap_err().to_string(), "The official service manifest is incomplete.");
        }
    }

    #[test]
    fn a_release_of_another_product_is_passed_over() {
        let asset = |name: &str, digest: &str| format!(r#"{{"name":"{name}","browser_download_url":"https://github.com/o/r/releases/download/v/{name}","digest":{digest},"size":5}}"#);
        let list = |digest: &str| format!(r#"[{{"assets":[{}]}},{{"prerelease":true,"assets":[{}]}},{{"assets":[{}]}}]"#, asset("desktop", "null"), asset("tool", "\"sha256:aa\""), asset("tool", digest));
        assert!(release(format!(r#"{{"assets":[{}]}}"#, asset("desktop", "null")).as_bytes(), "o/r", "tool").unwrap().is_none());
        assert_eq!(release(list("\"sha256:bb\"").as_bytes(), "o/r", "tool").unwrap().unwrap().digest.as_deref(), Some("sha256:bb"));
        assert!(release(list("null").as_bytes(), "o/r", "tool").is_err());
    }

    #[test]
    fn the_antigravity_manifest_must_name_googles_own_file() {
        let manifest = |url: &str| format!(r#"{{"version":"1.6.5","url":"{url}","sha512":"{}"}}"#, "a".repeat(128));
        let good = format!("{GEMINI_FILES}1.6.5/linux-x64/cli_linux_x64.tar.gz");
        assert_eq!(gemini_offer(manifest(&good).as_bytes(), false).unwrap().kind, Kind::TarGz);
        assert!(gemini_offer(manifest(&good).as_bytes(), true).is_err());
        assert!(gemini_offer(manifest("https://storage.googleapis.com/other/x.tar.gz").as_bytes(), false).is_err());
    }
}
