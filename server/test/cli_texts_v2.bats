#!/usr/bin/env bats
# What the CLI says to people (issue 1554): no help names zmx.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

@test "cli texts: no help of the CLI names zmx" {
  CONTRACT="$REPO_DIR/src/cli/golden/contract.json" python3 - <<'PY'
import json, os, re, subprocess
zmx = os.environ["ZMX"]
contract = json.load(open(os.environ["CONTRACT"]))
paths = [tuple(c["path"]) for c in contract["commands"]]
seen, found = set(), []
while paths:
    path = paths.pop()
    # `help` lists every command again; `ssh` runs the real ssh.
    if path in seen or len(path) > 3 or "help" in path or path[:1] == ("ssh",):
        continue
    seen.add(path)
    out = subprocess.run([zmx, *path, "--help"], capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
    text = out.stdout + out.stderr
    if re.search("zmx", text, re.I):
        found.append(" ".join(path) or "(root)")
    # The subcommands that the help lists, also the ones that v1 did not have.
    section = text.split("SUBCOMMANDS:", 1)[1] if "SUBCOMMANDS:" in text else ""
    for line in section.splitlines():
        m = re.match(r"  (\S+)", line)
        if m and not line.startswith("   "):
            paths.append(path + (m.group(1),))
assert len(seen) > 60, len(seen)
assert not found, "zmx in the help of: %s" % ", ".join(found)
PY
}
