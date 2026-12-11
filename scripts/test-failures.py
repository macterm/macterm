#!/usr/bin/env python3
"""Print the failure messages of a test result bundle.

xcbeautify --quiet prints only the names of the failed tests, and CI keeps
no result bundle. scripts/test.sh runs this script when a test run fails, so
that the log has the text of each failure.

Usage: test-failures.py <path.xcresult>
"""

import json
import subprocess
import sys


def walk(node, path, out):
    name = node.get("name", "")
    kind = node.get("nodeType")
    if kind == "Failure Message":
        out.append((" / ".join(path), name))
        return
    if kind in ("Test Case", "Arguments"):
        path = path + [name]
    for child in node.get("children", []):
        walk(child, path, out)


def main():
    if len(sys.argv) != 2:
        print("usage: test-failures.py <path.xcresult>", file=sys.stderr)
        return 2
    result = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", sys.argv[1]],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        print(f"xcresulttool failed: {result.stderr.strip()}", file=sys.stderr)
        return 1
    failures = []
    for node in json.loads(result.stdout).get("testNodes", []):
        walk(node, [], failures)
    if not failures:
        return 0
    print("Failure messages:")
    for test, message in failures:
        print(f"  {test}")
        for line in message.splitlines()[:20]:
            print(f"    {line}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
