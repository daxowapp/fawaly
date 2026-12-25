# Public source security review — 2026-11-07

Scope: this repository's public `main` history, publishable files, source configuration, and local macOS runtime checks. This is an engineering review, not an independent penetration test or security certification.

## Published credentials

Gitleaks 8.30.1, obtained from its official release and checksum-verified, scanned the public history and a clean public checkout. No real API key, OAuth access/refresh token, GitHub token, private signing key, or account credential was found. The single default-rule finding was the **Ed25519 public verification key** in `SignedCatalog.swift`. It is constructed as `Curve25519.Signing.PublicKey` and verifies catalog signatures; it cannot sign catalogs or authenticate to a provider.

`.gitleaks.toml` retains the default rules and exempts only that exact public value in that exact source file for the generic API-key rule. A disposable synthetic credential still triggered the detector with the configuration enabled. No file or commit is broadly excluded from secret detection. The workflow checks public history with redacted output, a pinned scanner checksum, a pinned checkout action, and read-only repository permissions.

Builds, downloaded runtimes, native account homes, machine-specific MCP files, private recovery logs, and original local recovery history are excluded from publication. Screenshots were visually inspected. Provider API URLs, service names, bundle IDs, and public signing identities are integration metadata, not credentials. Local user/account data is not needed to build or run CI.

## Fixes and evidence

- The installer checks the expected Apple Developer ID for new Codex, Claude Code, and Kimi downloads and when reusing an already-present managed installation target. Separately installed CLI executables remain user-managed. The actual installed official tools passed independent signature checks. Unsigned managed runtime fixtures are rejected before downloading or executing them.
- A zero-exit `Not logged in` message no longer passes the Codex sign-in check. A regression failed before repair and passed afterward.
- Login/setup processes now use private process groups and nonblocking pipes. Output stays in bounded memory, including on cancellation. A fixture with an orphan holding stdout reproduced a three-second hang before the fix and completed promptly afterward.
- Failed Kimi verification clears the provisional connected marker. Kimi sign-out removes this app's complete isolated native profile, including cached provider configuration; it does not claim to revoke every server-side session.
- Gemini runs through Google's own Antigravity CLI (`agy`), unmodified. The installer takes it only from Google's release bucket, compares the published SHA-512 and requires Google's Developer ID (`EQHXZ8M8AV`). Fawaly never reads its sign-in: it asks `agy login --status`. Each worker run denies commands, MCP tools, URL reads and its own settings folder, never buys extra credits, and uses `--no-server` so that the task stays inside the macOS sandbox.
- Ordinary worker sandboxes now protect `.git` metadata writes, in addition to comparison snapshots. A real sandbox fixture can edit a source file but cannot rewrite Git configuration.
- Supporting Kimi jobs use a private assignment `HOME` so settings watchers do not require read access to the real user home. The invocation regression keeps this boundary explicit. A real native Kimi request returned the exact expected marker after this change; a diagnostic monitor observed no real-home watcher error.
- The optional manual HTTPS transport receives its endpoint and in-memory key together, refuses redirects, and does not persist the key. The reviewed source does not contain a host-rebinding credential bug.
- Codex's isolated auth file was checked as mode `0600`. Native credentials stay local and are not part of this repository.

## Deliberate boundaries and remaining risks

User-scoped MCP registration makes the team available across the configured primary client's sessions. Native client approval policies still apply. An approved project remains approved until revoked; its contents may be read or changed during delegated work and sent to the selected provider. Keep secrets out of task context and review real changes independently. A model report or recorded primary review is not proof by itself.

The macOS sandbox provides filesystem write boundaries and selected home-directory read restrictions; it is not a complete system-wide read or network sandbox. Native CLI processes require their own authentication access and provider network access. This review does not prove resistance to every prompt injection or malicious local process running as the same user. Provider binaries, upstream releases, and account policies remain external dependencies.

No production-signed/notarized Fawaly installer, official quota accounting, automatic paid fallback, or complete historical feature parity is claimed. See [Verification.md](Verification.md) for reproducible checks and live-test limits.

## 0.7.0 additions

API keys are stored in Keychain by agent and exact endpoint, never exported or synced. Fixture tests exercised real Keychain creation/update/read/removal and destination isolation. HTTP redirects and automatic cookies/credentials are disabled; plaintext endpoints are restricted to loopback. API tools use approved directory descriptors, reject symlinks/hardlinks and Git aliases, skip dataless files, bound file/response sizes, coordinate writes and check previously read digests. Local request caps stop before network calls, and roster availability distinguishes an exhausted local cap from authentication. Provider-reported tokens are optional; no account balance or price is invented.

An independent native Claude review found Git case aliasing, dataless reads, listing/descriptor bounds and updater state/lease defects. The coordinating primary inspected and repaired the code, added regressions, and recorded a partial adoption rather than accepting every advisory claim. Preferences use no-follow regular-file reads, coordinated atomic writes, allowlisted schema validation and revision comparison before publishing; remote application requires an idle-engine lease and explicit user confirmation.

Sparkle's official package is pinned to 2.10.1 and its resolved revision/checksum. The update verification key is public; the private signing key stays in the publisher's login Keychain. Ad-hoc builds cannot self-update. Developer ID/notarization and real installer/update acceptance remain external release gates, not inferred from passing tests. The source and full Git history are scanned before publication. No binary installer is published by the packaging script.

## 1.0 additions (reviewed 2026-12-25, before the beta)

The author read the changed engine, setup, storage and connection code again with this question: what can a worker, a download, a client or a damaged file make the app do? This is not an independent review.

- **Earlier versions of project files** are kept in the app's private folder (`0700`) for 30 days, so a task can be taken back. That includes any secret file in the project that is not in a skipped folder. Workers cannot read the folder: their sandbox denies the contents of the home folder except the project and the worker's own sign-in folder. Taking a task back holds the project's lock, never follows a link out of the project, never overwrites a file that changed since, and undoes itself when it fails half way. Removing the app with its settings moves the copies to the Trash with the rest of its data.
- **Long work** runs in a process of its own with a clean environment: none of the client's variables or open files reach it. A worker left behind by a crash is stopped only when its process number and its start time both match. Only folders the app itself made for workers are deleted. Only the user and the configured primary can start, change or read long work, and an unapproved project stops it.
- **Tool updates** need the publisher's checksum and Apple Developer ID, and the new tool must start in an empty home before it replaces the old one in one step. The list of accepted Apple teams can change only through a list signed with the update key and with a higher revision. Team IDs are checked against a strict pattern, because they go into a code requirement.
- **Claude Code tokens** are no longer read or stored. An old one is deleted at sign-out and when the app is removed with its settings.
- **Plan limits**: the MiniMax plan key goes only to a fixed address on MiniMax's own host, and redirects are refused. Codex is asked through its own program, and the app does not read its sign-in.
- **The problem report** names no project, file, task, account or key, and leaves out what a service said in its own words. The app sends nothing; the user copies or posts it.
- **Editors and other MCP programs.** Connecting one adds a single server entry to its own settings file. The file is edited as text: comments and other entries stay byte for byte, the result is parsed again and compared before it is saved, and a file that cannot be read or has the same key twice is refused. An entry with the team's name that is not this app's is never replaced or removed. The hooks run only the app's launcher, print nothing from the user's files, and any failure lets the edit go on. They are a guardrail for the model, not a security boundary: a program can still change files through a shell command. Codex's own review of new hooks is not bypassed; the app only reads whether the user approved them. The app also does not turn off any program's question before it uses a team tool.
- **The first task** opens the page a worker made. It must be a regular file, so a link to something else is refused.

Found and fixed in this review: the first task followed a link instead of refusing it, and long work accepted parts too long for any worker. Still open: the Windows/Linux preview was not reviewed again, and removing the app was tested on fixtures only.

### What the plans allow (publishers' own pages, read 2026-12-25)

- **Kimi Code**: plans are "for personal interactive use only", and "scripted batch execution" is named as outside normal use; accounts can be limited ([guidelines](https://www.kimi.com/en/help/kimi-code/community-guidelines)). So Kimi gets single tasks and batches that a person's conversation waits for, and never long work. Whether every batch counts as interactive is Kimi's call, not ours.
- **MiniMax**: the plan key may be used in any compatible tool, is "designed for individual, interactive developer use", and pay-as-you-go is recommended for production ([FAQ](https://platform.minimax.io/docs/m-plan/faq.md)). Nothing forbids long work; requests may be slowed down. When a plan runs out MiniMax uses bought Credits unless the user turned that off in their account.
- **ChatGPT**: `codex exec` is documented for scripts and scheduled jobs and reuses the saved sign-in, with API keys as the recommended default for automation ([docs](https://learn.chatgpt.com/docs/non-interactive-mode.md)).

This is a reading of public pages, not legal advice, and publishers change them.
