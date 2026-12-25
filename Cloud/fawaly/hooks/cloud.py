"""Hooks for Claude Code cloud sessions. On the user's own computer the Fawaly app installs
its own hooks, so these say nothing there. Every failure lets the work go on."""
import json
import os
import re
import sys
import tempfile

# Shorter pieces cost less to write than to explain to a worker and review.
LONG = 25

ORDER = (
    "The user connected their Fawaly team, workers on their own Mac that run on their other subscriptions, and wants "
    "every project to use it so that Claude writes less. Its tools end in fawaly_team__delegate, __result, __review and "
    "__status; if they are deferred, load them with ToolSearch (query \"fawaly\"). Hand over every bounded piece that "
    "writes more than about {long} lines, such as features, tests, pages, translations and documents, before writing it "
    "yourself. Commit and push your branch first, then pass repo, branch and commit; the worker edits a copy on the Mac "
    "and you get back a patch file to apply with git. Give a precise brief: goal, files, constraints, checks. Name files "
    "instead of pasting them. Send independent pieces as parallel calls. Then read the diff, run the checks, and fix "
    "small things yourself. Do small edits, questions, git and final review yourself. If the tools are missing, the Mac "
    "is not linked to this session: for work worth handing over, call connect_device once if you have it, otherwise do "
    "the work yourself and tell the user in one line that Fawaly was not reachable."
).format(long=LONG)
REMINDER = "Fawaly is on: hand pieces of more than about {} lines to the team's delegate tool before writing them yourself.".format(LONG)
HOLD = (
    "This writes {} lines. The user wants pieces this long to go to their Fawaly team first. Push the branch and call the "
    "team's delegate tool (ToolSearch \"fawaly\" if it is not loaded) with repo, branch, commit and a precise brief. If the "
    "team is not reachable, or this content is already decided word for word, make the same edit again and it will go through."
)


def state_file(session):
    name = re.sub(r"[^A-Za-z0-9_-]", "", str(session))[:128]
    folder = os.path.join(tempfile.gettempdir(), "fawaly-cloud-{}".format(os.getuid()))
    os.makedirs(folder, mode=0o700, exist_ok=True)
    return os.path.join(folder, name + ".json") if name else None


def in_repository(path, cwd):
    folder = os.path.dirname(os.path.realpath(os.path.join(cwd or "/", path)))
    while True:
        if os.path.exists(os.path.join(folder, ".git")):
            return True
        parent = os.path.dirname(folder)
        if parent == folder:
            return False
        folder = parent


def written_lines(tool):
    parts = [tool] + [part for part in tool.get("edits") or [] if isinstance(part, dict)]
    texts = [part.get(key) for part in parts for key in ("content", "new_string", "new_source")]
    return sum(len(text.splitlines()) for text in texts if isinstance(text, str))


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
    if event != "pre-tool-use" or not file:
        return None
    if data.get("tool_name", "").endswith("__delegate"):
        settled = True
    else:
        tool = data.get("tool_input") or {}
        path = tool.get("file_path") or tool.get("notebook_path")
        lines = written_lines(tool)
        if os.path.exists(file) or lines <= LONG or not path or not in_repository(path, data.get("cwd")):
            return None
        settled = False
    # Written before the edit is held, so that nothing is ever held twice in one request.
    with open(file, "w") as out:
        json.dump({"delegated": settled}, out)
    if settled:
        return None
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                   "permissionDecisionReason": HOLD.format(lines)}}


if __name__ == "__main__":
    if os.environ.get("CLAUDE_CODE_REMOTE") == "true" and len(sys.argv) == 2:
        try:
            answer = respond(sys.argv[1], json.load(sys.stdin))
        except Exception:
            answer = None
        if answer:
            print(json.dumps(answer))
