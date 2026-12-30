# Sudo Interns on Windows and Linux

The Windows and Linux app lives in [`Desktop/`](../Desktop). It is a Tauri 2 app with a Rust core and a plain HTML, CSS and JavaScript interface. The macOS app stays native SwiftUI. Both have the same version number, pages, MCP tools, team model, skills catalog, copy and artwork.

**Status: public preview, version 1.2.1.** [Installers](https://github.com/daxowapp/fawaly/releases/tag/desktop-v1.2.1) are unsigned and come from CI. See [what has been tested](#what-has-been-tested).

## Install

| System | Package | Notes |
| --- | --- | --- |
| Windows x64, arm64 | `*-setup.exe` (recommended) or `.msi` | Needs the Microsoft Edge WebView2 runtime. SmartScreen will warn, because the installer is unsigned. Choose the EXE: removing the MSI does not remove the team connection. |
| Ubuntu, Debian | `.deb` | `sudo apt install ./file.deb` |
| Fedora, RHEL family | `.rpm` | `sudo dnf install ./file.rpm` |
| Other Linux | `.AppImage` | `chmod +x`, then run. Needs FUSE 2. |

**Coming from 0.7.0?** Install the new version over it with the same kind of package. Your team, its connection, keys, sign-ins and saved tasks stay. The app says when a newer version is out, and you download and install it yourself.

API keys need a system secret store: Windows Credential Manager, or a Secret Service provider such as GNOME Keyring or KWallet on Linux. If none is available, cloud API keys are not saved. Local assistants keep working.

## Who can lead the team

Codex, Claude Code, Gemini, Cursor (Grok Build), VS Code with GitHub Copilot, Devin Desktop, Zed, or any other program that supports MCP. The app looks for them on your computer and says before you choose whether it can hold that program to the team.

| Program | What the app does |
| --- | --- |
| Claude Code, Gemini, VS Code (Copilot), Devin Desktop | Adds hooks to the program's own settings. They hold a direct edit in an approved project until it delegates or you allow it. A few small edits pass. |
| Codex | Same, once you approve the hooks inside Codex, one time. |
| Cursor | Same on Linux. **On Windows it gets instructions only.** Cursor starts hooks there through a script that can block every edit without saying so. |
| Zed, any other MCP program | Instructions only, so it can skip the team. |

Files changed through a shell command are not held or counted. You can turn the hooks off on the **Rules** page. The app cannot make a model follow instructions, so it also checks: when your advisor policy is **Important**, the engine refuses the first project delegation of each session until the primary has tried to consult. A busy or failing advisor does not block the work.

## What keeps file edits inside the approved project

The app states the actual limit on every job, and in **Settings → What works on this computer**.

| Assistant | Windows | Linux |
| --- | --- | --- |
| API and local assistants | Enforced by the app. File tools only, no shell. | Same. |
| Codex, Claude Code (also with a GLM or MiniMax plan), Gemini | **Tool-level.** Limited by each CLI's own settings. The OS does not enforce it. | Enforced by the kernel (Landlock), inside the project tree. `.git` is monitored, not protected: changes are flagged for review. |
| Kimi | **Off for project edits** unless you opt in, with no boundary. On text tasks nothing in the OS limits its Read tool, so it could read any file your account can open. | Same as Codex on Linux. |

If a Linux kernel lacks Landlock, native workers cannot edit projects unless you allow it on the Rules page, and Kimi's text tasks have the same limit as on Windows.

On Linux, a job's background processes are ended before the job is reported. A hostile worker can get around this by killing the helper that supervises it. Any process it leaves running is still held by Landlock.

## When a worker stops, and what costs money

A worker that reaches a limit, fails or runs out of time rests, and the next one in your order takes the task over with whatever was half done. It never rolls over to a worker billed per use, unless you allowed that on the Rules page. An agent cannot turn it on.

Long work runs in a process of its own and goes on after you close the chat or the app. On Windows the app keeps the computer awake for it. **On Linux it does not:** if the computer sleeps, the work goes on when it wakes up. Kimi takes no part in long work, because its plan is for interactive use only. Uninstalling the app ends long work after the parts under way.

Each result lists the project files that changed while the worker ran, because a worker's report is only a claim. The list leaves out `.git` and `node_modules`, includes changes anyone else made at the same time, and is missing for projects of more than 50,000 files.

## Not available yet

- Updates that install themselves. The app only tells you about a new version.
- Comparing assistants, the menu bar, notifications, the morning check, opening at login, preference sync, and handing work over from Claude cloud sessions. These are on the Mac only.
- Removing a `.deb` or `.rpm` cannot clear a user's agent settings, because it runs as root. Use **Settings → Advanced → Disconnect the team and remove my data** first.
- Removing the Windows `.msi` does not remove the team connection. Your agent keeps the registration and can still start the team. Before removing the MSI, use **Settings → Advanced → Disconnect the team and remove my data**. That also deletes this app's task log, keys and sign-ins. To keep them, use **Disconnect team** in the primary's menu on the Team page instead. The EXE installer's uninstaller removes the team connection itself, so the EXE is the recommended package.
- Sign-ins for Codex, Claude Code and Kimi are files managed by each official CLI, in a private app folder. They are not in the system secret store. Gemini keeps its own sign-in there, and the app never reads it.
- Publisher signature checks on the CLIs the app downloads. The app uses HTTPS to official hosts only and compares each download with the official published checksum. On Windows and Linux it does not check a publisher signature, as the Mac app does. The checksum catches a download damaged or changed on the way. It cannot catch a release replaced at the source, because the checksum is published in the same place as the file. The app then runs the new CLI once to confirm it works, with your user account's access.

## What has been tested

Results for 1.2.1 from the [checks of its pull request](https://github.com/daxowapp/fawaly/pull/17/checks), on GitHub-hosted runners. These are real installs of the published packages on those virtual machines, not on physical devices. The runs with real Claude Code further down used the 0.7.0 packages and were not repeated.

| System | Arch | Packages built | Install, launch, relaunch, remove | Page rendered in English and Arabic | Full onboarding by UI automation | Official CLIs ran |
| --- | --- | --- | --- | --- | --- | --- |
| Windows Server 2022 | x64 | NSIS, MSI | Yes, both | Yes | Yes | Yes |
| Windows Server 2025 | x64 | Same x64 build | Yes, both | Yes | **No:** the driver refused WebView2 156 when 0.7.0 was tested | Not run |
| Windows 11 | arm64 | NSIS, MSI | Yes, both | Yes | **No:** same | Yes |
| Ubuntu 22.04 | x64 | deb, rpm, AppImage | deb yes, AppImage launch | Yes | Yes | Not run |
| Ubuntu 24.04 | x64 | Same x64 build | deb yes, AppImage launch | Yes | Yes | Yes |
| Ubuntu 24.04 | arm64 | deb, rpm, AppImage | deb yes, AppImage launch | Yes | Yes | Yes |
| Fedora 42 (container) | x64, arm64 | rpm from above | Yes | Yes | No | Not run |

The official CLIs that were downloaded and started are Codex, Claude Code, Kimi and Gemini.

**Upgrade from 0.7.0**, on Windows Server 2022 with the EXE and on Ubuntu 24.04 with the deb: the public 0.7.0 was downloaded, set up and given a task, and 1.2.1 was installed over it. The team, its connection to Codex and the finished task were still there.

Full onboarding means: a fresh profile, the real interface, downloading the official Codex CLI, registering the team in Codex's real settings while keeping another MCP server, then consult, delegate and review, and seeing the task after a relaunch. On these runs the primary was a script and the model was a local fake. **That shows the app, engine and tools work. It does not show that a real model chooses to consult, delegate and review.** The next section covers real models.

### Real Claude Code

| Role | Systems | Result | Run |
| --- | --- | --- | --- |
| Primary | Windows Server 2022 x64, Ubuntu 24.04 x64, three runs each | 6 of 6 consulted, recorded a decision, delegated, read the result, ran the tests and recorded a review | [42655160307](https://github.com/daxowapp/fawaly/actions/runs/42655160307) |
| Worker | Windows Server 2022 x64, Ubuntu 24.04 x64 | Fixed a real bug. On Linux it ran under the Landlock helper | [42655170078](https://github.com/daxowapp/fawaly/actions/runs/42655170078) |

The primary got a goal only, with no mention of the team: find out why a project's unit tests fail, fix the code, and follow its notes. Its advisor and worker were local stand-ins. Its own edit tools were denied by the test, so this does not show whether it would delegate when it is allowed to edit. In the worker test the primary was a script, and the Claude credential was placed directly in the system secret store, because the app only offers browser sign-in.

Two earlier results changed the product. With the first wording, a real model made the fix itself and never used the team, on both systems. With the new wording, one of two Windows runs delegated without consulting, which led to the engine check described above.

Also verified on the 0.7.0 packages, in run [42655164403](https://github.com/daxowapp/fawaly/actions/runs/42655164403):

- The MSI on clean Windows Server 2022, Windows Server 2025 and Windows 11 arm64 machines: install, launch, relaunch, English and Arabic page, removal.
- Cancelling the EXE uninstall at the prompt that the app is running leaves the app, the team registration and another MCP server in place. A normal uninstall afterwards removes the registration.
- An uninstall with `/UPDATE` keeps the team registration. After a normal uninstall and reinstall, the first launch of a newer version restores it. The newer version was simulated.
- Real Developer Daily feeds and a real Skills download, checksum check and install, on Windows Server 2022 and Ubuntu 24.04.

Also verified in CI:

- Linux: a hostile process under Landlock could not write outside the project through absolute paths, `..`, symlinks or child processes, could not read outside files or move files across the boundary, and could not read the home folder.
- Linux: a child that detaches with `setsid` is ended when its worker exits and when the supervising helper is stopped.
- Windows: file tools refuse junctions that lead outside the project.
- The system secret store round-trips on Windows and Linux. On Linux, with no Secret Service, it fails closed.
- Uninstalling the EXE on Windows Server 2022 removes the team registration and keeps the other MCP server.
- The team's hooks for Codex, Gemini, Copilot and Devin Desktop run on Windows from a user folder with a space in its name, in cmd and in PowerShell, whichever each program uses. The programs themselves were not started for this.
- The `disconnect` command on Ubuntu removes the team registration and keeps the other MCP server.

Not verified:

- Codex or Kimi as a real primary or worker on these systems, and Codex's own Windows sandbox. These need accounts.
- A real primary working with a real advisor and a real worker together.
- Browser sign-in through a real provider account on these systems.
- An upgrade with the MSI, the rpm or the AppImage.
- Cursor, VS Code, Devin Desktop and Zed themselves on these systems. Their settings files are checked by automated tests.
- Real OpenRouter requests. This needs a key. The logic has automated tests with simulated responses.
- Physical machines, desktop environments beyond the runners' X virtual display, antivirus products, and SmartScreen behavior.

## Build from source

Requires Rust stable. Linux also needs the WebKitGTK 4.1 development packages listed in [the workflow](../.github/workflows/desktop.yml).

```sh
cargo test --manifest-path Desktop/Cargo.toml -p fawaly-core -p fawaly-engine
cargo install tauri-cli --locked
cargo build --manifest-path Desktop/Cargo.toml -p fawaly-engine --release
```

Copy the engine to `Desktop/app/src-tauri/binaries/sudo-interns-engine-<target-triple>`, adding `.exe` on Windows. Then run `cargo tauri build` from `Desktop/app/src-tauri`.

Licensed AGPL-3.0-or-later. Original idea and name by [Ahmed Nagdy](https://nagdy.me/). Skills keep their authors' credit and licenses.
