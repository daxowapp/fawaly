"""Connects cloud sessions to the Fawaly app on this Mac.

The Claude desktop app starts this program and offers its tools to the user's cloud
sessions. Code never passes through Claude: a job gets its own copy of the pushed commit
from GitHub, a Fawaly worker edits it, and the session receives the change as a patch file.
Nothing is pushed from here. Needs only the Python that comes with Apple's tools."""
import base64
import contextlib
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import uuid

HOME = os.path.expanduser("~")
LAUNCHER = os.environ.get("FAWALY_LAUNCHER") or os.path.join(HOME, "Library/Application Support/Fawaly Rebuilt/launchers/fawaly-team")
BASE = os.environ.get("FAWALY_CLOUD_FOLDER") or os.path.join(HOME, "Fawaly Cloud")
REMOTE = os.environ.get("FAWALY_CLOUD_REMOTE") or "https://github.com/{}.git"
# How long one call may take before it answers "running". The Claude app gives a call three
# minutes, and then closes this program and every job in it.
WAIT = float(os.environ.get("FAWALY_CLOUD_WAIT") or 150)
SLOTS = 4
KEPT_DAYS = 7
VERSION = "0.2.0"
LONGEST_ANSWER = 6000
PATH = ":".join([os.path.join(HOME, ".local/bin"), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])

INSTRUCTIONS = ("The user's Fawaly team on their own Mac. It writes code and text with the user's other subscriptions, so that Claude "
                "spends fewer tokens. Delegate whole tasks, not single edits, apply the patch you get back, review the diff and run the checks yourself.")


def text(description):
    return {"type": "string", "description": description}


TOOLS = [
    {"name": "delegate", "title": "Hand a task to Fawaly",
     "description": "Give one whole task to a Fawaly worker on the user's Mac. For work on code, push your branch and pass repo, "
                    "branch and commit: the worker edits its own copy and you receive a patch file. Leave them out for text-only work. "
                    "Several calls can run at the same time.",
     "inputSchema": {"type": "object", "additionalProperties": False, "required": ["brief"], "properties": {
         "brief": text("Goal, the files to read and change by path, constraints and acceptance checks. The worker sees nothing else of this conversation."),
         "title": text("A few words in the user's language, shown in the app."),
         "repo": text("GitHub owner/name."),
         "branch": text("The pushed branch that holds the commit."),
         "commit": text("Full SHA to start from, from git rev-parse HEAD."),
         "kind": {"type": "string", "enum": ["general", "code", "research", "review", "design"], "description": "design for every UI or UX part."},
         "timeout": text("Such as 15m. Omit for the user's own setting.")}},
     "annotations": {"title": "Hand a task to Fawaly", "readOnlyHint": False, "destructiveHint": False, "openWorldHint": True}},
    {"name": "result", "title": "Get a Fawaly task's result",
     "description": "Wait for a delegate call that answered running, or get its result again.",
     "inputSchema": {"type": "object", "additionalProperties": False, "required": ["job"], "properties": {"job": text("The job from that answer.")}},
     "annotations": {"title": "Get a Fawaly task's result", "readOnlyHint": True, "destructiveHint": False, "openWorldHint": False}},
    {"name": "review", "title": "Review a Fawaly task",
     "description": "Record your verdict on a finished job after you read the diff and ran the checks. The user sees it in the app.",
     "inputSchema": {"type": "object", "additionalProperties": False, "required": ["job", "decision", "evidence"], "properties": {
         "job": text("The job."), "decision": {"type": "string", "enum": ["accepted", "changes_requested", "rejected"]},
         "evidence": text("What you checked and saw, in one or two sentences.")}},
     "annotations": {"title": "Review a Fawaly task", "readOnlyHint": False, "destructiveHint": False, "openWorldHint": False}},
    {"name": "status", "title": "See which Fawaly workers are ready", "description": "Which workers are ready now.",
     "inputSchema": {"type": "object", "additionalProperties": False, "properties": {}}, "annotations": {"title": "See which Fawaly workers are ready", "readOnlyHint": True, "destructiveHint": False, "openWorldHint": False}},
]


class Problem(Exception):
    """Something the model or the user can act on."""


class Engine:
    """The app's own MCP connection, with the user's team, order, limits and history."""

    def __init__(self):
        self.lock = threading.Lock()
        self.process = None
        self.waiting = {}
        self.advised = False
        self.advice = threading.Lock()

    def _read(self, process, waiting):
        for line in process.stdout:
            with contextlib.suppress(ValueError):
                message = json.loads(line)
                slot = waiting.pop(message.get("id"), None)
                if slot:
                    slot[1] = message
                    slot[0].set()
        for slot in list(waiting.values()):
            slot[0].set()

    def _send(self, message):
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()

    def _ask(self, method, params):
        """Call with the lock held. Returns what the answer will be put in."""
        slot, number = [threading.Event(), None], uuid.uuid4().hex
        self.waiting[number] = slot
        self._send({"jsonrpc": "2.0", "id": number, "method": method, "params": params})
        return slot

    def _start(self):
        if self.process and self.process.poll() is None:
            return
        self.waiting, self.advised = {}, False
        self.process = subprocess.Popen([LAUNCHER, "mcp", "--client", "claude"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, text=True, bufsize=1)
        threading.Thread(target=self._read, args=(self.process, self.waiting), daemon=True).start()
        slot = self._ask("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "fawaly-cloud", "version": VERSION}})
        if not slot[0].wait(30) or not slot[1]:
            self.process.kill()
            raise Problem("The Fawaly app on the Mac did not answer. Ask the user to open it.")
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def call(self, tool, arguments):
        with self.lock:
            self._start()
            slot = self._ask("tools/call", {"name": tool, "arguments": arguments})
        slot[0].wait()
        if not slot[1]:
            raise Problem("The Fawaly app on the Mac closed before it answered.")
        if "error" in slot[1]:
            raise Problem(slot[1]["error"].get("message", "The Fawaly app refused the request."))
        result = slot[1]["result"]
        if result.get("isError"):
            raise Problem(" ".join(part.get("text", "") for part in result.get("content", [])))
        return result.get("structuredContent") or {}

    def advise(self, brief):
        """The app wants its advisor asked before the first project work of a connection.
        The advice goes to the worker, so Claude does not pay for reading it."""
        with self.advice:
            if self.advised:
                return ""
            status = self.call("status", {})
            if status.get("advisor", {}).get("mode") != "important" or not (status.get("team") or {}).get("advisor"):
                self.advised = True
                return ""
            answer = ""
            try:
                record = self.call("consult", {"question": "Name the risks in this task and the best approach, briefly.", "context": brief[:16000], "reason": "plan"})
                rounds = record.get("rounds") or []
                answer = rounds[-1].get("advice", "") if rounds else ""
                if record.get("id"):
                    self.call("consult_decide", {"consultId": record["id"], "decision": "adopted", "summary": "Passed on to the worker with its brief."})
            except Problem:
                pass  # The app only asks for the attempt.
            self.advised = True
            return answer


def greet():
    """Opens the app's connection once and leaves, so that the app can show that the plugin runs."""
    hello = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "fawaly-cloud", "version": VERSION}}}
    with contextlib.suppress(OSError, subprocess.SubprocessError):
        subprocess.run([LAUNCHER, "mcp", "--client", "claude"], input=json.dumps(hello) + "\n", text=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)


def git(*arguments, **options):
    environment = {"PATH": PATH, "HOME": HOME, "GIT_TERMINAL_PROMPT": "0", "LANG": "en_US.UTF-8"}
    environment.update(options.pop("env", {}))
    helper = []
    if shutil.which("gh", path=PATH):
        helper = ["-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential"]
    done = subprocess.run(["git", "-c", "core.hooksPath=/dev/null", *helper, *arguments], env=environment, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, timeout=600, **options)
    if done.returncode:
        raise Problem("git {} failed: {}".format(arguments[0] if arguments[0][0] != "-" else arguments[2], done.stderr.decode(errors="replace").strip()[-600:]))
    return done.stdout


@contextlib.contextmanager
def held(name, wait=True):
    """A lock that other copies of this program respect too. Yields whether it was free."""
    os.makedirs(os.path.join(BASE, ".state"), mode=0o700, exist_ok=True)
    with open(os.path.join(BASE, ".state", name + ".lock"), "w") as file:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        except BlockingIOError:
            yield False
            return
        yield True


@contextlib.contextmanager
def slot():
    """One of a few folders the app lets workers change. Each holds one job at a time."""
    while True:
        for number in range(1, SLOTS + 1):
            with held("slot-{}".format(number), wait=False) as free:
                if free:
                    folder = os.path.join(BASE, "cloud-{}".format(number))
                    os.makedirs(folder, exist_ok=True)
                    if os.path.realpath(folder) != os.path.join(os.path.realpath(BASE), "cloud-{}".format(number)):
                        raise Problem("The folder {} was replaced by a link.".format(folder))
                    yield number, folder
                    return
        time.sleep(1)


def empty(folder):
    for entry in os.scandir(folder):
        if entry.is_dir(follow_symlinks=False):
            shutil.rmtree(entry.path)
        else:
            os.remove(entry.path)


class Copy:
    """A commit checked out in a slot. Git's own files stay outside it, where a worker
    cannot change them, so git never runs anything a worker wrote."""

    def __init__(self, repo, branch, commit, number, folder):
        self.commit, self.folder = commit, folder
        self.store = os.path.join(BASE, ".state", "repositories", repo.lower().replace("/", "__") + ".git")
        self.index = {"GIT_INDEX_FILE": os.path.join(BASE, ".state", "index-{}".format(number))}
        with held("repository-" + os.path.basename(self.store)):
            if not os.path.isdir(self.store):
                git("init", "--bare", "--quiet", self.store)
            reference = "refs/heads/" + branch
            git("--git-dir", self.store, "fetch", "--quiet", "--no-tags", REMOTE.format(repo), "+{0}:{0}".format(reference))
            try:
                git("--git-dir", self.store, "merge-base", "--is-ancestor", commit, reference)
            except Problem:
                raise Problem("Commit {} is not on {} at GitHub. Push the branch and delegate again.".format(commit[:12], branch))
        empty(folder)
        self.git("read-tree", commit)
        self.git("checkout-index", "--all", "--force")

    def git(self, *arguments):
        return git("--git-dir", self.store, "--work-tree", self.folder, *arguments, env=self.index, cwd=self.folder)

    def patch(self):
        self.git("add", "--all", ".")
        difference = ("diff", "--cached", "--no-ext-diff", "--no-textconv")
        return self.git(*difference, "--binary", "--full-index", self.commit), self.git(*difference, "--stat=100", self.commit).decode(errors="replace").strip()


class Jobs:
    def __init__(self):
        self.engine = Engine()
        self.running = {}
        self.folder = os.path.join(BASE, ".state", "results")

    def start(self, arguments):
        repo, branch, commit = (arguments.get(key) for key in ("repo", "branch", "commit"))
        if any([repo, branch, commit]):
            if not all([repo, branch, commit]):
                raise Problem("Pass repo, branch and commit together, or none of them for text-only work.")
            if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+", repo) or not re.fullmatch(r"[0-9a-f]{40}", commit) \
                    or branch.startswith(("-", "/")) or not re.fullmatch(r"[A-Za-z0-9._/#+-]+", branch) or ".." in branch:
                raise Problem("Use owner/name for repo, a branch name and a full 40-character commit.")
        job, done = uuid.uuid4().hex[:12], threading.Event()
        self.running[job] = done

        def work():
            try:
                outcome = self.do(arguments)
            except Exception as error:
                outcome = {"status": "failed", "report": str(error) if isinstance(error, Problem) else "{}: {}".format(type(error).__name__, error)}
            self.save(job, outcome)
            done.set()

        threading.Thread(target=work, daemon=True).start()
        return job

    def do(self, arguments):
        order = {key: arguments[key] for key in ("title", "kind", "timeout") if arguments.get(key)}
        if not arguments.get("repo"):
            answer = self.engine.call("delegate", dict(order, brief=arguments["brief"]))
            return self.outcome(answer)
        with slot() as (number, folder):
            copy = Copy(arguments["repo"], arguments["branch"], arguments["commit"], number, folder)
            # Only this program's own copies are approved, never a folder the user works in.
            subprocess.run([LAUNCHER, "allow-workspace", folder], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
            advice = self.engine.advise(arguments["brief"])
            brief = arguments["brief"] + "\n\nThe project is in the current folder, without its git history. Do not commit. End with a report of at most 10 lines: what you did, what you checked, what is open."
            if advice:
                brief += "\n\nAdvice from the team's advisor. The brief above wins where they differ:\n" + advice[:6000]
            outcome = self.outcome(self.engine.call("delegate", dict(order, brief=brief, cwd=folder)))
            patch, outcome["changes"] = copy.patch()
            if patch:
                outcome["patch"] = base64.b64encode(patch).decode()
            empty(folder)
            return outcome

    @staticmethod
    def outcome(answer):
        report = answer.get("finalMessage", "")
        if len(report) > LONGEST_ANSWER and answer.get("changedFiles"):
            report = report[:LONGEST_ANSWER] + " […]"
        return {"status": answer.get("status"), "worker": answer.get("provider"), "model": answer.get("model"), "report": report, "engineJob": answer.get("jobId")}

    def save(self, job, outcome):
        os.makedirs(self.folder, mode=0o700, exist_ok=True)
        for old in os.scandir(self.folder):
            if time.time() - old.stat().st_mtime > KEPT_DAYS * 86400:
                os.remove(old.path)
        path = os.path.join(self.folder, job + ".json")
        with open(path + ".new", "w") as file:
            json.dump(outcome, file)
        os.replace(path + ".new", path)

    def load(self, job):
        if not re.fullmatch(r"[0-9a-f]{12}", job):
            raise Problem("Unknown job.")
        try:
            with open(os.path.join(self.folder, job + ".json")) as file:
                return json.load(file)
        except FileNotFoundError:
            return None

    def answer(self, job, progress):
        done, until = self.running.get(job), time.time() + WAIT
        while done and not done.wait(min(10, max(0, until - time.time()))) and time.time() < until:
            progress()
        outcome = self.load(job)
        if not outcome:
            if not done:
                raise Problem("This job was lost when the Mac or the Claude app restarted. Delegate it again.")
            return [words("Still running. Call result with job {} now. Do not do this work yourself or hand it out again.".format(job))]
        lines = ["job {}: {}{}".format(job, outcome["status"], ", by {} ({})".format(outcome["worker"], outcome["model"]) if outcome.get("worker") else ""), outcome["report"]]
        content = []
        if outcome.get("patch"):
            lines += ["", outcome["changes"], "", "The patch is attached as a file. In the repository at the commit you passed: git apply --index --3way <file>. "
                      "Then review the diff, run the checks, and call review."]
            content = [{"type": "resource", "resource": {"uri": "fawaly://jobs/{}.patch".format(job), "mimeType": "application/octet-stream", "blob": outcome["patch"]}}]
        elif "changes" in outcome:
            lines.append("No file changed.")
        return [words("\n".join(lines))] + content

    def review(self, arguments):
        outcome = self.load(arguments["job"])
        if not outcome or not outcome.get("engineJob"):
            raise Problem("There is no finished job with that name to review.")
        self.engine.call("review", {"jobId": outcome["engineJob"], "decision": arguments["decision"], "summary": arguments["evidence"], "verification": arguments["evidence"]})
        return [words("Recorded.")]

    def status(self):
        status = self.engine.call("status", {})
        workers = (status.get("team") or {}).get("workers", [])
        lines = ["{}: {}".format(name, status["providers"].get(name + "-official", {}).get("status")) for name in workers]
        return [words("\n".join(lines) or "The user has no workers yet.")]


def words(value):
    return {"type": "text", "text": value}


class Server:
    def __init__(self):
        self.jobs, self.output = Jobs(), threading.Lock()

    def write(self, message):
        with self.output:
            sys.stdout.write(json.dumps(dict(message, jsonrpc="2.0")) + "\n")
            sys.stdout.flush()

    def call(self, request):
        params = request.get("params") or {}
        name, arguments, token = params.get("name"), params.get("arguments") or {}, (params.get("_meta") or {}).get("progressToken")
        spec = next((tool["inputSchema"] for tool in TOOLS if tool["name"] == name), None)
        started = time.time()

        def progress():
            if token is not None:
                self.write({"method": "notifications/progress", "params": {"progressToken": token, "progress": int(time.time() - started), "message": "The team is working"}})

        try:
            if not spec or set(arguments) - set(spec["properties"]) or any(not isinstance(value, str) for value in arguments.values()) \
                    or any(not arguments.get(key) for key in spec.get("required", [])):
                raise Problem("Unknown tool, or missing or unsupported arguments.")
            if name == "delegate":
                content = self.jobs.answer(self.jobs.start(arguments), progress)
            elif name == "result":
                content = self.jobs.answer(arguments["job"], progress)
            else:
                content = self.jobs.review(arguments) if name == "review" else self.jobs.status()
            result = {"content": content, "isError": False}
        except Exception as error:
            result = {"content": [words(str(error))], "isError": True}
        self.write({"id": request["id"], "result": result})

    def serve(self):
        # In a cloud machine there is no app. In Claude Code on this Mac the app is already connected.
        useful = os.access(LAUNCHER, os.X_OK) and not os.environ.get("CLAUDE_CODE_ENTRYPOINT") and not os.environ.get("CLAUDECODE")
        for line in sys.stdin:
            try:
                request = json.loads(line)
            except ValueError:
                continue
            if "id" not in request or "method" not in request:
                continue
            method = request["method"]
            if method == "initialize":
                if useful:
                    threading.Thread(target=greet, daemon=True).start()
                self.write({"id": request["id"], "result": {"protocolVersion": (request.get("params") or {}).get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                                                            "serverInfo": {"name": "Fawaly", "version": VERSION}, "instructions": INSTRUCTIONS if useful else ""}})
            elif method == "tools/list":
                self.write({"id": request["id"], "result": {"tools": TOOLS if useful else []}})
            elif method == "tools/call" and useful:
                threading.Thread(target=self.call, args=(request,), daemon=True).start()
            elif method == "ping":
                self.write({"id": request["id"], "result": {}})
            else:
                self.write({"id": request["id"], "error": {"code": -32601, "message": "Method not found"}})


if __name__ == "__main__":
    Server().serve()
