"""The speed of a switch to another tab or project (issue 1606).

The app logs what each switch costs its main thread (`SwitchTimer`). A
runner's speed changes from day to day, so the limit of each path is a ratio
to the plain switch between two tabs with one shell each, in the same run.
That plain switch has a limit in ms.

The numbers are of a Debug build. Most of a switch is SwiftUI and AppKit,
which are release code in each build.
"""

import re
import statistics

from _harness import wait_for, wait_for_load

ROUNDS = 12

# A slow machine is no fault of the app. These limits find a path that became
# much slower, as the Markdown tab was before PR 1442.
PLAIN_LIMIT_MS = 150
RATIO_LIMITS = {
    "project screen": 2.0,
    "tab of another project": 2.0,
    "tab with 4 panes": 2.5,
    "Markdown tab": 2.0,
}

LINE = re.compile(r"switch to=(\S+) first=([\d.]+) later=([\d.]+)")


def _switches(app, content):
    return [
        (float(first), float(later))
        for to, first, later in LINE.findall(app.app_log())
        if to.lower() == content.lower()
    ]


def _switch(app, kind, content):
    """Switch to a tab or a project screen, and return its times."""
    count = len(_switches(app, content))
    app.cli(kind, "select", content)
    return wait_for(
        lambda: _switches(app, content)[count:],
        interval=0.05,
        message=f"the times of a switch to {kind} {content}",
    )[0]


def _markdown(path):
    section = "## Part {0}\n\nSome *text* with `code` and a [link](https://example.com).\n\n- one\n- two\n\n```sh\necho {0}\n```\n\n"
    path.write_text("# Notes\n\n" + "".join(section.format(i) for i in range(60)))
    return path


def test_switch_speed(app, tmp_path, capsys):
    home = app.key_window_project()
    tabs = [app.cli_json("tab", "new")["tabs"][0]["id"] for _ in range(4)]
    plain, other, grid, markdown = tabs
    app.cli("grid", "2x2", "--tab", grid)
    app.cli("open", str(_markdown(tmp_path / "notes.md")), "--tab", markdown)

    projects = []
    try:
        for name in ("Screen", "Elsewhere"):
            folder = tmp_path / name
            folder.mkdir()
            projects.append(app.cli_json("project", "create", str(folder))["projects"][0]["id"])
        screen, elsewhere = projects
        for tab in app.cli_json("tab", "list", "--project", screen)["tabs"]:
            app.cli("tab", "close", tab["id"], "--force")
        far = app.cli_json("tab", "list", "--project", elsewhere)["tabs"][0]["id"]

        paths = {
            "plain": ("tab", other),
            "project screen": ("project", screen),
            "tab of another project": ("tab", far),
            "tab with 4 panes": ("tab", grid),
            "Markdown tab": ("tab", markdown),
        }
        wait_for_load(4, timeout=120)
        times = {name: [] for name in paths}
        # The first round makes the views and is no warm switch.
        for round_number in range(ROUNDS + 1):
            for name, (kind, content) in paths.items():
                _switch(app, "tab", plain)
                found = _switch(app, kind, content)
                if round_number:
                    times[name].append(found)
    finally:
        app.cli("project", "select", home, check=False)
        for project in projects:
            app.cli("project", "remove", project, "--force", check=False)

    # The lower quartile: a busy machine makes a switch slower, never faster.
    first = {name: statistics.quantiles([t[0] for t in found], n=4)[0] for name, found in times.items()}
    later = {name: statistics.quantiles([t[1] for t in found], n=4)[0] for name, found in times.items()}
    report = "\n".join(
        f"{name:24} first {first[name]:6.1f} ms  x{first[name] / first['plain']:.2f}  later {later[name]:6.1f} ms"
        for name in paths
    )
    # A run that passes prints the numbers too.
    with capsys.disabled():
        print(f"\n{report}")
    assert first["plain"] < PLAIN_LIMIT_MS, report
    slow = [name for name, limit in RATIO_LIMITS.items() if first[name] > limit * first["plain"]]
    assert not slow, f"{', '.join(slow)} is over its limit\n{report}"
