"""Hooks for Claude Code cloud sessions. On the user's own computer the Fawaly app installs
its own hooks, so these say nothing there. Every failure lets the work go on."""
import json
import os
import re
import sys
import tempfile

# Claude pays for the whole conversation again at every step, so a worker saves most when it
# takes a task with all its steps, and nothing when it types a few lines Claude already decided.
STEPS = 8

ORDER = (
    "The user connected their Fawaly team, workers on their own Mac that run on their other subscriptions, and wants "
    "every project to use it so that Claude spends less. Its tools end in fawaly_team__delegate, __result, __review and "
    "__status; if they are deferred, load them with ToolSearch (query \"fawaly\"). Most of Claude's cost is the "
    "conversation being read again at every step, so hand over whole tasks early: a feature, a test file, a page, a "
    "refactor, a document, research or a long translation, with its reading and writing. Do not explore or "
    "draft it yourself first. Commit and push your branch, then pass repo, branch and commit; the worker edits a copy on "
    "the Mac and you get back a patch file to apply with git. Give a precise brief: goal, files, constraints, checks. "
    "Name files instead of pasting them. Send independent tasks as parallel calls in one step. Then apply the patch, run "
    "the checks and show the diff in one command, and fix small things yourself. Do edits of a few lines, questions, git "
    "and final review yourself. If the tools are missing, the Mac is not linked to this session: for work worth handing "
    "over, call connect_device once if you have it, otherwise do the work yourself and tell the user in one line that "
    "Fawaly was not reachable."
)
REMINDER = "Fawaly is on: if this needs more than a few steps, hand the whole task to the team's delegate tool before you start on it."
NUDGE = (
    "You have taken {} steps on this request without the user's Fawaly team. If a sizeable part is still to be written or "
    "looked up, hand it over now with the delegate tool (ToolSearch \"fawaly\" if it is not loaded). If only small steps are "
    "left, or the team is not reachable, carry on."
).format(STEPS)


def state_file(session):
    name = re.sub(r"[^A-Za-z0-9_-]", "", str(session))[:128]
    folder = os.path.join(tempfile.gettempdir(), "fawaly-cloud-{}".format(os.getuid()))
    os.makedirs(folder, mode=0o700, exist_ok=True)
    return os.path.join(folder, name + ".steps") if name else None


def context(event, text):
    return {"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}


def respond(event, data):
    file = state_file(data.get("session_id", ""))
    if event == "session-start":
        return context("SessionStart", ORDER)
    if event == "prompt":
        if file and os.path.exists(file):
            os.remove(file)
        return context("UserPromptSubmit", REMINDER)
    if event != "post-tool-use" or not file:
        return None
    # One line for each step, because steps can end at the same moment.
    delegated = data.get("tool_name", "").endswith("__delegate")
    with open(file, "a") as out:
        out.write("delegated\n" if delegated else "step\n")
    with open(file) as steps:
        lines = steps.read().split()
    if len(lines) == STEPS and "delegated" not in lines:
        return context("PostToolUse", NUDGE)
    return None


if __name__ == "__main__":
    # Without the shell's "|| true" the hook itself must always exit 0 and stay silent on failure.
    try:
        if os.environ.get("CLAUDE_CODE_REMOTE") == "true" and len(sys.argv) == 2:
            try:
                answer = respond(sys.argv[1], json.load(sys.stdin))
            except Exception:
                answer = None
            if answer:
                print(json.dumps(answer))
    except BaseException:
        pass
