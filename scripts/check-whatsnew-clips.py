#!/usr/bin/env python3
"""Check the clips of the What's New sheet (design/012 section 4).

Each file in Macterm/Resources/whatsnew must be an .mp4 that the sheet names
(WhatsNewClip in Macterm/Views/WhatsNewClipPlayer.swift), at most 400 KB, and
all clips together at most 5 MB. Over the budget, cut the demo shorter: do not
encode it harder. A folder with no clips passes.
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CLIPS = ROOT / "Macterm/Resources/whatsnew"
PLAYER = ROOT / "Macterm/Views/WhatsNewClipPlayer.swift"
CLIP_LIMIT = 400 * 1024
TOTAL_LIMIT = 5 * 1024 * 1024


def known_ids() -> set[str]:
    text = PLAYER.read_text()
    body = text[text.index("enum WhatsNewClip") :]
    body = body[: body.index("\n}\n")]
    return set(re.findall(r'case \w+ = "([^"]+)"', body))


def main() -> int:
    ids = known_ids()
    if not ids:
        print(f"No clip ids in {PLAYER.relative_to(ROOT)}.")
        return 1
    files = sorted(p for p in CLIPS.iterdir() if p.is_file() and not p.name.startswith(".")) if CLIPS.is_dir() else []
    problems = []
    total = 0
    for path in files:
        name = path.relative_to(ROOT)
        size = path.stat().st_size
        total += size
        if path.suffix != ".mp4":
            problems.append(f"{name}: not an .mp4 file.")
        elif path.stem not in ids:
            problems.append(f"{name}: WhatsNewClip has no case for {path.stem}.")
        if size > CLIP_LIMIT:
            problems.append(f"{name}: {size // 1024} KB. The limit for one clip is 400 KB.")
    if total > TOTAL_LIMIT:
        problems.append(f"The clips are {total // 1024} KB together. The limit is 5120 KB.")
    if problems:
        print("\n".join(problems))
        print("Cut the demo shorter. Do not encode it harder (design/012 section 4).")
        return 1
    print(f"{len(files)} clip(s), {total // 1024} KB together.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
