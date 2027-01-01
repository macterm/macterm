#!/usr/bin/env python3
"""Check the clips of What's New in Macterm v2 (design 019 section 6).

Each file in Macterm/WhatsNew/clips must be an .mp4 that the English file
names, at most 400 KB, and all clips together at most 5 MB. Each clip that a
file names must exist. Over the budget, cut the demo shorter: do not encode
it harder.
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
FOLDER = ROOT / "Macterm/WhatsNew"
CLIPS = FOLDER / "clips"
LANGUAGES = ["en", "ko", "zh-Hans"]
CLIP_LIMIT = 400 * 1024
TOTAL_LIMIT = 5 * 1024 * 1024


def named_clips(language: str) -> list[str]:
    text = (FOLDER / language / "WhatsNew.md").read_text()
    return re.findall(r'src="\.\./clips/([^"]+)"', text)


def main() -> int:
    problems = []
    named = set()
    for language in LANGUAGES:
        for clip in named_clips(language):
            named.add(clip)
            if not (CLIPS / clip).is_file():
                problems.append(f"{language}/WhatsNew.md: clips/{clip} does not exist.")
    files = sorted(p for p in CLIPS.iterdir() if p.is_file() and not p.name.startswith(".")) if CLIPS.is_dir() else []
    total = 0
    for path in files:
        name = path.relative_to(ROOT)
        size = path.stat().st_size
        total += size
        if path.suffix != ".mp4":
            problems.append(f"{name}: not an .mp4 file.")
        elif path.name not in named:
            problems.append(f"{name}: no What's New file names it.")
        if size > CLIP_LIMIT:
            problems.append(f"{name}: {size // 1024} KB. The limit for one clip is 400 KB.")
    if total > TOTAL_LIMIT:
        problems.append(f"The clips are {total // 1024} KB together. The limit is 5120 KB.")
    if problems:
        print("\n".join(problems))
        print("Cut the demo shorter. Do not encode it harder (design 019 section 6).")
        return 1
    print(f"{len(files)} clip(s), {total // 1024} KB together.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
