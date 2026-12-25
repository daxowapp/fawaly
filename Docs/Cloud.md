# Fawaly in Claude cloud sessions

[الشرح بالعربي المصري](Cloud.ar.md)

Claude Code sessions that run in Anthropic's cloud cannot see the Fawaly app on a Mac. The Claude plugin in `Cloud/fawaly` connects them, without a relay server and without opening a port.

## How it works

1. The user adds the plugin to their Claude account once. The app shows how, from the Home page or from the bottom of the Team page, and says when the plugin has reached this Mac. Every new cloud session gets its hooks, and the Claude desktop app on the Mac starts its small server and offers the server's tools to cloud sessions that are linked to that computer.
2. The hooks ask Claude to hand over whole tasks before it starts on them, and ask once more when a request has taken 8 steps without the team. They never block anything.
3. Claude pushes its branch and calls `delegate` with a brief, the repository, the branch and the commit. The server fetches that commit from GitHub with the Mac's own GitHub login, puts it in a folder under `~/Fawaly Cloud`, and asks the Fawaly app for a worker. The app applies the user's own team, order, limits and subscriptions-only rule.
4. The session gets a short report and a patch. Claude applies the patch, reviews the diff and runs the checks.

The server never pushes. Git's own files stay outside the folder that the worker can change.

## What it needs

- The Mac awake, with Fawaly 1.0 or later installed and the Claude desktop app open.
- The cloud session linked to that computer.
- Git and Python 3 from Apple's Command Line Tools, and the GitHub CLI signed in for private repositories.
- A newly added plugin can take up to 20 minutes to start on the Mac, because the Claude desktop app looks for new plugins every 20 minutes.

Without them the session does the work itself and says that Fawaly was not reachable.

## Limits

- A worker runs through its own provider, so the brief and the project files it reads go to that provider, as with any job in the app. The advisor, when it is on, sees the brief.
- The server can fetch every repository that the Mac's GitHub login can read.
- A job ends if the Claude desktop app closes while it runs.
- The first job of a repository downloads its history, which takes a while for a large one.

## Releasing the plugin

Raise `version` in `Cloud/fawaly/.claude-plugin/plugin.json` and `VERSION` in `server/bridge.py` together. Before a release, run Anthropic's directory checks:

`claude plugin validate Cloud/fawaly --profile directory --strict`

The directory and the marketplace in this repository both follow `main`, so a merge there is what people receive.

## Tests

`python3 Cloud/tests/test_cloud.py` uses a stand-in for the app and a local repository, and needs no account.
