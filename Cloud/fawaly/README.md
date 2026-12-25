# Fawaly for Claude Code cloud sessions

Fawaly is a free Mac app that manages a team of AI coding assistants you already subscribe to, such as Z.AI, MiniMax, Kimi, Codex or Gemini, or a model that runs on your Mac with Ollama. This plugin lets your Claude Code cloud sessions hand work to that team. Claude plans and reviews, a worker on your Mac writes, and you get the change back as a patch in the session.

## What you need

- A Mac that is awake, with [Fawaly](https://daxow.com/fawaly) 1.0 or later, Claude Code as its primary, and at least one worker.
- The Claude desktop app open on that Mac, signed in to the same account, and the cloud session linked to that computer.
- Git and Python 3 from Apple's Command Line Tools (`xcode-select --install`), and the GitHub CLI signed in if your repositories are private.

Without the Mac, Claude does the work itself and says that Fawaly was not reachable.

## Install

Add it from the [plugins page](https://claude.ai/customize/plugins) of your Claude account, so that your cloud sessions and your Mac both get it. In Claude Code itself:

```
/plugin install fawaly --marketplace daxowapp/fawaly
```

## Examples

- "Add tests for the checkout page and hand the writing to my Fawaly team."
- "Translate the texts in `locales/en.json` to Arabic with Fawaly, then check the result."
- "Which of my Fawaly workers are ready now?"

## What it runs

- **Hooks, only in cloud sessions.** `hooks/cloud.py` adds a short text at the start of a session and with each request. It tells Claude that you want whole tasks handed to your team. If a request has taken 8 steps without the team, it says so once. It never blocks a tool. From what Claude Code passes to it, it uses only the session's id and the name of the tool, to count steps in a small file in the temporary folder of the cloud machine. On your own computer the hooks do nothing.
- **A local server, only on your Mac.** The Claude desktop app starts `server/bridge.py`. It offers four tools: `delegate`, `result`, `review` and `status`. When it starts, it opens the Fawaly app's connection for a moment, so that the app can show you that the plugin is connected.

Both are plain Python that uses only the standard library. Nothing is downloaded or installed.

## Where your data goes

- **GitHub.** For work on code, the server fetches the commit that Claude pushed, with the GitHub login that Git or the GitHub CLI already has on your Mac. The login goes only to GitHub. The server can fetch any repository that login can read, and it never pushes.
- **The provider of the worker.** The brief and the project files the worker reads go to the assistant that takes the task, on your own account there, as with every task in the Fawaly app. If you have an advisor in your team, it sees the brief. A worker that runs with Ollama keeps them on your Mac.
- **Nobody else.** Fawaly has no server in between, and no analytics. See the [privacy policy](https://daxow.com/fawaly/privacy).

On your Mac, copies of the code are kept under `~/Fawaly Cloud`. A worker's copy is emptied when its task ends. Results are kept for 7 days, and the Git history of each repository stays there, so that the next task starts faster. You can delete the folder at any time.

## If something does not work

- **Claude says that Fawaly was not reachable.** Check that the Mac is awake, that the Claude desktop app is open, and that the session is linked to it. A newly added plugin can take up to 20 minutes to start there.
- **"The Fawaly app on the Mac did not answer."** Open the app. Its system check names what is missing and fixes it.
- **"git fetch failed".** Sign in on the Mac with `gh auth login`, and check that you can open the repository.

[Support](https://daxow.com/fawaly/support) · support@daxow.com · [Report a problem](https://github.com/daxowapp/fawaly/issues)

Fawaly is independent software by Daxow. It is not affiliated with Anthropic. Licence: AGPL-3.0-or-later.
