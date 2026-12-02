#!/usr/bin/env python3
"""Check that a Release app refuses every Debug action.

A Debug action (`debug_only` on the method, `pane.pinch`, `pane.scroll` and
the others) is under `#if DEBUG` in the app (`AppActions`), so a Release
build answers `unknown_method`. The unit tests run in Debug, so only a
Release app can show it. `scripts/older-macos-smoke.sh` runs this against
the Release app that it started.

The list of methods comes from the bundled server (`api list --json`), so a
new Debug action is checked with no change here. Each call sends the
required arguments that its schema names (`api describe`), so that the
CLI sends the request. The app must refuse it before it reads them.

    release-debug-actions.py <bundled macterm> <server socket> <session>
"""

import json
import subprocess
import sys


def run(*args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        sys.exit(f"error: no answer in 30 s: {' '.join(args)}")


def describe(zmx, name):
    result = run(zmx, "api", "describe", name)
    if result.returncode != 0:
        sys.exit(f"error: api describe {name} failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def sample(schema, defs, session, key=None):
    """A value that the schema accepts. A field `id` is the session."""
    if "$ref" in schema:
        return sample(defs[schema["$ref"].split("/")[-1]], defs, session, key)
    if "enum" in schema:
        return schema["enum"][0]
    kind = schema.get("type")
    if isinstance(kind, list):
        kind = next(k for k in kind if k != "null")
    if kind == "object":
        return {
            name: sample(schema["properties"][name], defs, session, name)
            for name in schema.get("required", [])
        }
    if kind == "array":
        return []
    if kind == "boolean":
        return False
    if kind in ("number", "integer"):
        return 1
    return session if key == "id" else "release-check"


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__.strip().splitlines()[-1].strip())
    zmx, socket, session = sys.argv[1:]

    listed = run(zmx, "api", "list", "--json")
    if listed.returncode != 0:
        sys.exit(f"error: api list failed: {listed.stderr.strip()}")
    names = [m["name"] for m in json.loads(listed.stdout)["methods"] if m.get("debug_only")]
    # An empty list proves nothing: the mark is gone, or the server is old.
    if not names:
        sys.exit("error: the server lists no debug_only method")

    failed = []
    for name in names:
        described = describe(zmx, name)
        args = sample(described["args"], described.get("$defs", {}), session)
        result = run(zmx, "api", "call", name, "--args", json.dumps(args), "--socket", socket)
        if result.returncode == 1 and "(unknown_method)" in result.stderr:
            print(f"   {name}: unknown_method")
        else:
            out = (result.stdout + result.stderr).strip()
            failed.append(f"{name} (exit {result.returncode}): {out}")
    if failed:
        sys.exit("error: the Release app did not refuse these Debug actions:\n  " + "\n  ".join(failed))


if __name__ == "__main__":
    main()
