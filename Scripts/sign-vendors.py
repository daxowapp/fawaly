#!/usr/bin/env python3
"""Sign a new list of publisher teams, for when a publisher changes its Apple team.

    python3 Scripts/sign-vendors.py --sign-update /path/to/Sparkle/bin/sign_update \
        --revision 1 codex=2DC432GLL2 kimi=2J9472RW75,NEWTEAM123

It writes updates/vendors.json. Pushing that file to main publishes it. The signature
comes from the Sparkle key in this Mac's Keychain, and the app refuses any other.
"""

import argparse
import base64
import json
import pathlib
import re
import subprocess
import tempfile

SPARKLE_ACCOUNT = "com.daxow.fawaly.updates"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--sign-update", required=True, type=pathlib.Path)
    parser.add_argument("--revision", required=True, type=int, help="one more than the last published list")
    parser.add_argument("teams", nargs="+", metavar="tool=TEAM[,TEAM]")
    options = parser.parse_args()
    teams = {}
    for entry in options.teams:
        tool, _, names = entry.partition("=")
        names = names.split(",")
        if tool not in {"codex", "claude", "kimi", "gemini"} or not 1 <= len(names) <= 3 or not all(re.fullmatch(r"[A-Z0-9]{10}", n) for n in names):
            parser.error(f"Not a tool with one to three team IDs: {entry}")
        teams[tool] = names
    output = pathlib.Path(__file__).resolve().parent.parent / "updates/vendors.json"
    if options.revision < 1:
        parser.error("The revision starts at 1.")
    if output.exists():
        last = json.loads(base64.b64decode(json.loads(output.read_text())["payload"]))["revision"]
        if options.revision <= last:
            parser.error(f"The published list has revision {last}.")
    payload = json.dumps({"revision": options.revision, "teams": teams}, sort_keys=True).encode()
    with tempfile.NamedTemporaryFile() as file:
        file.write(payload)
        file.flush()
        signature = subprocess.run([options.sign_update, "--account", SPARKLE_ACCOUNT, "-p", file.name],
                                   check=True, capture_output=True, text=True).stdout.strip()
    if len(base64.b64decode(signature, validate=True)) != 64:
        parser.error("Sparkle did not return an EdDSA signature.")
    output.write_text(json.dumps({"payload": base64.b64encode(payload).decode(), "signature": signature}, indent=2) + "\n")
    print(output)


if __name__ == "__main__":
    main()
