#!/usr/bin/env python3
"""Print the failure messages of a test result bundle.

xcbeautify --quiet prints only the names of the failed tests, and CI keeps
no result bundle. scripts/test.sh runs this script when a test run fails, so
that the log has the text of each failure.

A crash of the test host has the message "Crash: <process>" only. The
bundle keeps the crash report as an attachment of the test, so the script
also prints the exception and the frames of the thread that crashed, and of
the main thread (issue 1317).

Usage: test-failures.py <path.xcresult>
"""

import json
import os
import subprocess
import sys
import tempfile

# The frames of each thread that a crash prints.
CRASH_FRAMES = 40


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


def frame_line(frame, images):
    image = images[frame.get("imageIndex", -1)] if frame.get("imageIndex", -1) < len(images) else {}
    name = image.get("name") or os.path.basename(image.get("path", "")) or "?"
    symbol = frame.get("symbol")
    where = f"{symbol} + {frame.get('symbolLocation', 0)}" if symbol else f"+{frame.get('imageOffset', 0):#x}"
    return f"{name}  {where}"


def crash_lines(text):
    """The exception and the frames of a crash report (.ips: a header line,
    then a JSON body)."""
    _, _, body = text.partition("\n")
    report = json.loads(body)
    images = report.get("usedImages", [])
    threads = report.get("threads", [])
    exception = report.get("exception", {})
    lines = [
        f"exception: {exception.get('type', '?')} {exception.get('signal', '')} {exception.get('subtype', '')}".rstrip(),
    ]
    reason = report.get("termination", {}).get("indicator")
    if reason:
        lines.append(f"termination: {reason}")
    asi = report.get("asi")
    if asi:
        for owner, messages in asi.items():
            for message in messages:
                lines.append(f"{owner}: {message}")
    faulting = report.get("faultingThread")
    shown = [faulting] if faulting is not None else []
    if 0 not in shown:
        shown.append(0)
    for index in shown:
        if index is None or index >= len(threads):
            continue
        thread = threads[index]
        title = "crashed thread" if index == faulting else "main thread"
        label = thread.get("queue") or thread.get("name") or ""
        lines.append(f"{title} {index} {label}".rstrip() + ":")
        for frame in thread.get("frames", [])[:CRASH_FRAMES]:
            lines.append(f"  {frame_line(frame, images)}")
    return lines


def crash_reports(bundle):
    """The crash reports of the bundle, by test identifier."""
    reports = {}
    with tempfile.TemporaryDirectory() as out:
        result = subprocess.run(
            ["xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", out],
            capture_output=True,
            text=True,
        )
        manifest = os.path.join(out, "manifest.json")
        if result.returncode != 0 or not os.path.exists(manifest):
            return reports
        with open(manifest) as file:
            entries = json.load(file)
        for entry in entries:
            for attachment in entry.get("attachments", []):
                name = attachment.get("exportedFileName", "")
                if not name.endswith(".ips"):
                    continue
                try:
                    with open(os.path.join(out, name)) as file:
                        lines = crash_lines(file.read())
                except (OSError, ValueError) as error:
                    lines = [f"the crash report does not read: {error}"]
                reports.setdefault(entry.get("testIdentifier", "?"), []).append(lines)
    return reports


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
    if any(message.startswith("Crash:") for _, message in failures):
        for test, reports in crash_reports(sys.argv[1]).items():
            for lines in reports:
                print(f"Crash report of {test}:")
                for line in lines:
                    print(f"  {line}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
