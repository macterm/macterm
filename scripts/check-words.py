#!/usr/bin/env python3
"""Check that no tracked file uses the word "workspace" for a project.

Macterm has one word for a row of the project tree and for a hidden project
(the pinned tabs, the scratch tabs, the quick terminal, a desktop widget):
"project" (design/010 section 11, WRITING.md). This check reads every tracked
text file and fails on each line that has "workspace" in any case, and on each
tracked path that has it, except for the uses below. Each use has its reason.
A symlink is not read: its target is.

To add an exception, add it here with its reason. Do not add an exception for
a project, a tab or the tabs of a project: write "project" or "tabs".

Exit status 1 means that a line was found.
"""

import os
import re
import subprocess
import sys

ROOT = subprocess.run(
    ["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True
).stdout.strip()

# Words inside a line, in any file, that are not about a project. The rest of
# the line is still checked.
ALLOWED_TOKENS = [
    # AppKit's class.
    "NSWorkspace",
    # The folder of a GitHub Actions run.
    "github.workspace",
    # The name of v1's file. The import reads it (design/010 section 8).
    "workspaces_v3.json",
    # The agent skill. Issue 0557 removes all skills.
    "macterm-workspace",
]

# Words that are allowed only in one file, with the reason.
FILE_TOKENS = {
    # The window manager AeroSpace calls a desktop space a workspace.
    "Macterm/Views/WindowAppearance.swift": ["hidden workspace"],
    # The field of v1's file.
    "MactermTests/Views/MainWindowTests.swift": ["workspaces: []"],
    "scripts/record-demos/record-demos.sh": [
        "Macterm a workspace",
        # The container path and the name of a demo project.
        "/workspace",
        "--project workspace",
        "project remove workspace",
    ],
    "scripts/record-demos/remote/Containerfile": ["COPY workspace", "/workspace"],
    # The flag of AeroSpace that names its focused desktop space.
    "scripts/record-demos/desktop/lib.sh": ["--workspace focused"],
    # The commands of AeroSpace for its desktop spaces.
    "scripts/record-demos/desktop/08-project-cards.sh": ["list-workspaces", "aerospace workspace"],
    # The key of version 1 of model.json, in prose.
    "server/src/model/model.zig": ["`workspaces`"],
}

# Files in which the word is not about a project, with the reason. Each one
# goes with the code that it names.
ALLOWED_FILES = {
    # The README of uv, which has workspaces of its own.
    "MactermTests/Markdown/Fixtures/uv.md": "another project's text",
    # This check names the word.
    "scripts/check-words.py": "the check",
    # The glossary names the word not to use.
    "WRITING.md": "the glossary",
    # The v1 import reads the keys of workspaces_v3.json. Issue 0228 removes
    # the import and these files.
    "Macterm/Persistence/V1TabsFile.swift": "v1 import",
    "Macterm/Model/ModelConversion.swift": "v1 import",
    "Macterm/App/AppState+Import.swift": "v1 import",
    "MactermTests/Persistence/V1TabsSerializerTests.swift": "v1 import",
    "MactermTests/Model/ModelConversionTests.swift": "v1 import",
    "scripts/e2e/test_v1_update.py": "v1 import",
    # What's New reads the v1 tabs to find the v1 host sessions.
    "Macterm/App/AppState+WhatsNew.swift": "v1 import",
    "Macterm/Remote/V1HostSessions.swift": "v1 import",
    "MactermTests/App/AppStateWhatsNewTests.swift": "v1 import",
    "MactermTests/Remote/V1HostSessionsTests.swift": "v1 import",
    # The server reads a model.json of version 1, which has `workspaces`.
    "server/src/model/file.zig": "version 1 of model.json",
    "server/src/model/tests.zig": "version 1 of model.json",
    "server/test/model_v2.bats": "version 1 of model.json",
    # The names of the removed protocol messages (`workspace.create`).
    "server/tools/schema.zig": "removed messages",
    # The agent skill. Issue 0557 removes all skills.
    "server/src/cli/skills/macterm-workspace/SKILL.md": "agent skill",
}

# Folders whose path has the word: the files of the demo project `workspace`.
ALLOWED_FOLDERS = ["scripts/record-demos/remote/workspace/"]

WORD = re.compile(r"workspace", re.IGNORECASE)


def tracked_files():
    out = subprocess.run(
        ["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, check=True
    ).stdout
    return [p for p in out.decode().split("\0") if p]


def allowed_path(path):
    if path in ALLOWED_FILES or any(path.startswith(p) for p in ALLOWED_FOLDERS):
        return True
    return not check_line(path, path)


def check_line(path, line):
    for token in ALLOWED_TOKENS + FILE_TOKENS.get(path, []):
        line = line.replace(token, "")
    return WORD.search(line) is not None


def main():
    found = []
    for path in tracked_files():
        full = os.path.join(ROOT, path)
        # A symlink (CLAUDE.md) is a second name of a file that is checked.
        if os.path.islink(full):
            continue
        if not allowed_path(path):
            found.append(f"{path}: the path has the word")
        if path in ALLOWED_FILES:
            continue
        try:
            with open(full, "rb") as f:
                data = f.read()
        except OSError as error:
            found.append(f"{path}: does not read: {error}")
            continue
        if b"\0" in data[:8192]:
            continue
        text = data.decode("utf-8", errors="replace")
        for number, line in enumerate(text.splitlines(), 1):
            if check_line(path, line):
                found.append(f"{path}:{number}: {line.strip()[:160]}")
    for entry in found:
        print(entry)
    if found:
        print(
            f"\n{len(found)} line(s) use the word workspace. Write project, or the tabs "
            "of a project (WRITING.md). An exception goes in scripts/check-words.py.",
            file=sys.stderr,
        )
        return 1
    print("No line uses the word workspace outside the exceptions.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
