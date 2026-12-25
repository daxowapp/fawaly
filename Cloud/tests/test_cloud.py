"""Runs the hooks and the bridge as Claude does, against a stand-in for the app and a local Git server folder."""
import base64
import json
import os
import subprocess
import sys
import tempfile
import unittest

PLUGIN = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "fawaly")

APP = """\
#!{python}
import json, os, sys, time
root = os.path.dirname(os.path.abspath(__file__))
def note(value): open(os.path.join(root, "log"), "a").write(json.dumps(value) + "\\n")
if sys.argv[1] == "allow-workspace":
    note(["allow", sys.argv[2]]); sys.exit()
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request: continue
    result = {{}}
    if request["method"] == "tools/call":
        name, given = request["params"]["name"], request["params"]["arguments"]
        note([name, given])
        value = {{}}
        if name == "status":
            value = {{"advisor": {{"mode": "important"}}, "team": {{"advisor": "gemini", "workers": ["zai"]}}, "providers": {{"zai-official": {{"status": "available"}}}}}}
        elif name == "consult":
            value = {{"id": "C1", "rounds": [{{"advice": "Mind the edge cases."}}]}}
        elif name == "delegate":
            if "slow" in given["brief"]: time.sleep(2)
            if "cwd" in given:
                note(["saw", sorted(os.listdir(given["cwd"]))])
                open(os.path.join(given["cwd"], "new.txt"), "w").write("made by a worker\\n")
                open(os.path.join(given["cwd"], "picture.bin"), "wb").write(bytes(range(256)))
                os.remove(os.path.join(given["cwd"], "old.txt"))
            value = {{"status": "completed", "provider": "zai-official", "model": "glm", "finalMessage": "Done.", "jobId": "J1", "changedFiles": ["new.txt"]}}
        result = {{"content": [], "structuredContent": value}}
        if "fail" in given.get("brief", ""): result = {{"isError": True, "content": [{{"type": "text", "text": "Every worker is resting."}}]}}
    print(json.dumps({{"jsonrpc": "2.0", "id": request["id"], "result": result}}), flush=True)
"""


def git(folder, *arguments):
    return subprocess.run(["git", "-c", "user.name=T", "-c", "user.email=t@example.com", "-C", folder, *arguments], check=True, stdout=subprocess.PIPE).stdout.decode().strip()


class Bridge(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = self.root = os.path.realpath(self.temporary.name)
        self.app = os.path.join(root, "app")
        with open(self.app, "w") as file:
            file.write(APP.format(python=sys.executable))
        os.chmod(self.app, 0o755)
        self.project = os.path.join(root, "github", "me", "site.git")
        os.makedirs(self.project)
        git(self.project, "init", "--quiet", "-b", "work")
        for name in ("old.txt", "kept.txt"):
            with open(os.path.join(self.project, name), "w") as file:
                file.write(name + "\n")
        git(self.project, "add", ".")
        git(self.project, "commit", "--quiet", "-m", "one")
        self.commit = git(self.project, "rev-parse", "HEAD")
        self.number = 0

    def open(self, **changes):
        environment = {key: value for key, value in os.environ.items() if not key.startswith("CLAUDE")}
        environment.update(FAWALY_LAUNCHER=self.app, FAWALY_CLOUD_FOLDER=os.path.join(self.root, "Fawaly Cloud"),
                           FAWALY_CLOUD_REMOTE=os.path.join(self.root, "github", "{}.git"), **changes)
        server = subprocess.Popen([sys.executable, os.path.join(PLUGIN, "server", "bridge.py")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=environment)
        self.addCleanup(lambda: (server.stdin.close(), server.stdout.close(), server.wait(10)))
        self.server = server
        self.ask("initialize", {"protocolVersion": "2025-06-18"})

    def ask(self, method, params=None):
        self.number += 1
        self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.number, "method": method, "params": params or {}}) + "\n")
        self.server.stdin.flush()
        while True:
            message = json.loads(self.server.stdout.readline())
            if message.get("id") == self.number:
                return message["result"]

    def call(self, name, **arguments):
        return self.ask("tools/call", {"name": name, "arguments": arguments})

    def log(self):
        with open(os.path.join(self.root, "log")) as file:
            return [json.loads(line) for line in file]

    def test_work_on_code_comes_back_as_a_patch_that_applies(self):
        self.open()
        result = self.call("delegate", brief="Build it", repo="me/site", branch="work", commit=self.commit)
        self.assertFalse(result["isError"], result)
        self.assertIn("completed, by zai-official (glm)", result["content"][0]["text"])
        clone = os.path.join(self.root, "clone")
        git(self.root, "clone", "--quiet", self.project, clone)
        patch = os.path.join(self.root, "change.patch")
        with open(patch, "wb") as file:
            file.write(base64.b64decode(result["content"][1]["resource"]["blob"]))
        git(clone, "apply", "--index", "--3way", patch)
        self.assertEqual(sorted(name for name in os.listdir(clone) if name != ".git"), ["kept.txt", "new.txt", "picture.bin"])
        log = self.log()
        self.assertEqual(next(entry[1] for entry in log if entry[0] == "saw"), ["kept.txt", "old.txt"], "the worker must not get git's own files")
        self.assertIn("Mind the edge cases.", next(entry[1]["brief"] for entry in log if entry[0] == "delegate"))
        self.assertEqual(os.listdir(os.path.join(self.root, "Fawaly Cloud", "cloud-1")), [])
        self.assertEqual(git(self.project, "for-each-ref", "--format=%(refname)"), "refs/heads/work", "nothing may be pushed")

    def test_a_long_job_answers_running_and_its_result_survives_a_restart(self):
        self.open(FAWALY_CLOUD_WAIT="0.5")
        first = self.call("delegate", brief="slow")["content"][0]["text"]
        self.assertIn("Still running", first)
        job = first.split("job ")[1].split()[0]
        for _ in range(20):
            text = self.call("result", job=job)["content"][0]["text"]
            if "Still running" not in text:
                break
        self.assertIn("Done.", text)
        self.open()
        self.assertIn("Done.", self.call("result", job=job)["content"][0]["text"])
        self.assertFalse(self.call("review", job=job, decision="accepted", evidence="Read it.")["isError"])
        self.assertEqual(self.log()[-1][1]["jobId"], "J1")

    def test_bad_requests_and_failures_are_told(self):
        self.open()
        self.assertIn("Push the branch", self.call("delegate", brief="x", repo="me/site", branch="work", commit="0" * 40)["content"][0]["text"])
        self.assertIn("resting", self.call("delegate", brief="fail")["content"][0]["text"])
        for wrong in ({"repo": "me/site"}, {"repo": "../x", "branch": "work", "commit": self.commit}, {"repo": "me/site", "branch": "--upload-pack=x", "commit": self.commit}):
            self.assertTrue(self.call("delegate", brief="x", **wrong)["isError"])
        self.assertTrue(self.call("result", job="../../x")["isError"])

    def test_it_offers_nothing_without_the_app_or_beside_it(self):
        self.open()
        self.assertEqual(len(self.ask("tools/list")["tools"]), 4)
        self.open(CLAUDE_CODE_ENTRYPOINT="cli")
        self.assertEqual(self.ask("tools/list")["tools"], [])
        os.remove(self.app)
        self.open()
        self.assertEqual(self.ask("tools/list")["tools"], [])


class Hooks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.folder = self.temporary.name
        os.mkdir(os.path.join(self.folder, "repo"))
        os.mkdir(os.path.join(self.folder, "repo", ".git"))

    def run_hook(self, event, remote="true", **data):
        environment = dict(os.environ, TMPDIR=self.folder, CLAUDE_CODE_REMOTE=remote)
        data = dict({"session_id": "s1", "cwd": os.path.join(self.folder, "repo")}, **data)
        done = subprocess.run([sys.executable, os.path.join(PLUGIN, "hooks", "cloud.py"), event], input=json.dumps(data), text=True, stdout=subprocess.PIPE, env=environment, check=True)
        return json.loads(done.stdout)["hookSpecificOutput"] if done.stdout else None

    def write(self, lines, name="repo/src/a.py", **options):
        return self.run_hook("pre-tool-use", tool_name="Write", tool_input={"file_path": os.path.join(self.folder, name), "content": "x\n" * lines}, **options)

    def test_long_writing_is_held_once_per_request(self):
        self.assertIsNone(self.write(5))
        self.assertEqual(self.write(80)["permissionDecision"], "deny")
        self.assertIsNone(self.write(80))
        self.assertIn("Fawaly", self.run_hook("prompt")["additionalContext"])
        self.assertEqual(self.write(80)["permissionDecision"], "deny")

    def test_nothing_is_held_after_handing_work_over(self):
        self.assertIsNone(self.run_hook("pre-tool-use", tool_name="mcp__remote-devices__plugin_fawaly_team__delegate", tool_input={}))
        self.assertIsNone(self.write(80))

    def test_it_leaves_other_folders_and_the_users_own_computer_alone(self):
        self.assertIsNone(self.write(80, name="notes.md"))
        self.assertIsNone(self.write(80, remote=""))
        self.assertIsNone(self.run_hook("session-start", remote=""))
        self.assertIn("delegate", self.run_hook("session-start")["additionalContext"])


if __name__ == "__main__":
    unittest.main()
