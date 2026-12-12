"""CLI input to a remote pane that works (design/011 §8, issue 0717).

`pane run` and `pane key` go to the local server, which sends them to the
host's server over one channel on the host's ssh master. The host is a
user-space sshd on 127.0.0.1, as the runner's own user, with a home and a
runtime folder of its own. The app connects to it through the instance's
ssh config (`MactermHarness.ssh_config`).

The host gets this build's server before the app connects: the app's
consent sheet needs a key press, and a CI runner cannot send one (no
Accessibility grant). `server/test/host_install.bats` and
`RemoteServersTests` test the install and the consent.
"""

import glob
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import tempfile
import uuid

import pytest

from _harness import sh, wait_for

HOST = "e2e-sshd"


def _logins(log):
    return _file_text(log).count("Accepted publickey")


@pytest.fixture(scope="module")
def ssh_host(app):
    """A user-space sshd with this build's server on the host side. The
    instance's ssh reaches it as `e2e-sshd`."""
    # No skip: a runner with no sshd fails the test.
    assert os.access("/usr/sbin/sshd", os.X_OK), "no /usr/sbin/sshd"
    # Keep the path short: the host's sockets must fit sun_path.
    root = tempfile.mkdtemp(prefix="mt-sshd-", dir="/tmp")
    home = os.path.join(root, "home")
    runtime = os.path.join(root, "hrun")
    log = os.path.join(root, "sshd.log")
    sshd = None
    try:
        for name in ("host_key", "user_key"):
            sh(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", os.path.join(root, name)], check=True)
        shutil.copy(os.path.join(root, "user_key.pub"), os.path.join(root, "authorized_keys"))

        # The server of this build, where `attach.sh` looks for it.
        gz = glob.glob(os.path.join(app.app, "Contents", "Resources", "server", "macterm-*-universal-macos.gz"))
        assert len(gz) == 1, gz
        key = re.fullmatch(r"macterm-([0-9a-f]+)-universal-macos\.gz", os.path.basename(gz[0])).group(1)
        bin_dir = os.path.join(home, ".local", "share", "macterm", "bin")
        os.makedirs(bin_dir)
        shutil.copy(app.cli_path, os.path.join(bin_dir, f"macterm-{key}"))

        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        config = os.path.join(root, "sshd_config")
        with open(config, "w") as f:
            f.write(
                f"Port {port}\n"
                "ListenAddress 127.0.0.1\n"
                f"HostKey {root}/host_key\n"
                f"AuthorizedKeysFile {root}/authorized_keys\n"
                "StrictModes no\n"
                "PasswordAuthentication no\n"
                "KbdInteractiveAuthentication no\n"
                "UsePAM no\n"
                f"PidFile {root}/sshd.pid\n"
                # The host's server must never be the instance's: its own
                # runtime folder and home.
                f"SetEnv HOME={home} MACTERM_RUNTIME_DIR={runtime} SHELL=/bin/sh\n"
            )
        sshd = subprocess.Popen(["/usr/sbin/sshd", "-D", "-f", config, "-E", log])
        wait_for(
            lambda: "Server listening" in _file_text(log),
            timeout=15,
            message="sshd to listen",
        )
        with open(app.ssh_config, "a") as f:
            f.write(
                f"Host {HOST}\n"
                "  HostName 127.0.0.1\n"
                f"  Port {port}\n"
                f"  IdentityFile {root}/user_key\n"
                "  IdentitiesOnly yes\n"
                "  StrictHostKeyChecking no\n"
                "  UserKnownHostsFile /dev/null\n"
                "  LogLevel ERROR\n"
            )
        yield {"log": log, "socket": os.path.join(runtime, ".server")}
    finally:
        app.cli("host", "disconnect", HOST, check=False)
        host = {"socket": os.path.join(runtime, ".server")}
        for session in _host_sessions(app, host):
            sh([app.cli_path, "session", "kill", session, "--socket", host["socket"]])
        if sshd is not None:
            sshd.send_signal(signal.SIGTERM)
            try:
                sshd.wait(timeout=5)
            except subprocess.TimeoutExpired:
                sshd.kill()
        shutil.rmtree(root, ignore_errors=True)


def _host_cli_json(app, host, *args):
    """A verb of the bundled CLI against the host's server, or None."""
    result = sh([app.cli_path, *args, "--json", "--socket", host["socket"]])
    if result.returncode != 0:
        return None
    return json.loads(result.stdout)


def _host_sessions(app, host):
    listed = _host_cli_json(app, host, "session", "list") if os.path.exists(host["socket"]) else None
    return {s["name"] for s in (listed or {}).get("sessions") or []}


def _host_text(app, host, session):
    """The text of the host's session, read from the host's server."""
    dumped = _host_cli_json(app, host, "pane", "dump", "--session", session, "--scrollback")
    return dumped["dump"]["text"] if dumped else ""


def _file_text(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def test_pane_run_and_pane_key_reach_a_remote_pane_over_the_master(app, ssh_host):
    """`pane run` and `pane key` to a remote pane that works: the text gets
    to the host's session, and sshd sees no login after the app's own."""
    projects = app.cli_json("project", "list")["projects"]
    original = next(p for p in projects if p.get("active"))
    try:
        app.cli("project", "create", f"{HOST}:/tmp", "--name", "sshremote", "--select")
        pane = wait_for(lambda: app.panes(), timeout=30, message="the remote pane")[0]
        session = pane["session"]
        # The app connected and its pane has a session on the host.
        wait_for(
            lambda: session in _host_sessions(app, ssh_host),
            timeout=60,
            message="the remote pane's session on the host",
        )
        logins = _logins(ssh_host["log"])
        assert logins >= 1, "the app logged in to the host"

        nonce = uuid.uuid4().hex[:8]
        result = app.pane_run(f"printf run-%s-done {nonce}", pane=pane["id"], check=False)
        assert result.returncode == 0, result.stderr
        wait_for(
            lambda: f"run-{nonce}-done" in _host_text(app, ssh_host, session),
            timeout=30,
            message="the output of pane run in the host's session",
        )

        nonce = uuid.uuid4().hex[:8]
        result = app.pane_run(f"printf key-%s-done {nonce}", pane=pane["id"], submit=False, check=False)
        assert result.returncode == 0, result.stderr
        result = app.cli("pane", "key", "return", "--pane", pane["id"], check=False)
        assert result.returncode == 0, result.stderr
        wait_for(
            lambda: f"key-{nonce}-done" in _host_text(app, ssh_host, session),
            timeout=30,
            message="the output after pane key in the host's session",
        )

        # Each request was a channel on the master, never a login.
        assert _logins(ssh_host["log"]) == logins
    finally:
        app.cli("project", "select", original["name"], check=False)
        app.cli("project", "remove", "sshremote", "--force", check=False)
