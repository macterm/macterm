#!/usr/bin/env bats
# Foreground reports (src/foreground.zig): the session sends the foreground
# process of its pty to a client that asks.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

# On macOS, KERN_PROCARGS2 holds the environment after the arguments, and a
# buffer that is too short gets the end of that data. The foreground here is
# a program that this test compiles, because the kernel shows no environment
# for a platform binary such as /bin/sleep. Linux reads /proc/<pid>/cmdline,
# which has no environment, so there the test passes with or without the fix.
@test "foreground: a process with an environment over 8 KB reports its args" {
  command -v cc >/dev/null || skip "needs a C compiler for the foreground program"
  printf '#include <unistd.h>\nint main(void) { pause(); return 0; }\n' > "$RT/waiter.c"
  cc -o "$RT/waiter" "$RT/waiter.c"
  BIG=$(printf 'x%.0s' $(seq 16384)) "$ZMX" _internal create-session outer -- /bin/sh
  python3 - <<'PY'
import os
from v2client import Client
c = Client("outer")
c.attach(foreground=True)
c.wait_msg("foreground")
c.type(os.environ["RT"] + "/waiter one two\r")
want = (os.environ["RT"] + "/waiter one two").encode()
c.wait(lambda: c.messages("foreground")[-1]["a"]["args"] == want, what="the waiter's args")
PY
}

@test "foreground: a shell that runs a script is named by the script" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os
from v2client import Client
script = os.environ["RT"] + "/tab-script.sh"
with open(script, "w") as f:
    # Not the last command: a shell can exec its last command.
    f.write("sleep 30\necho done\n")
c = Client("s1")
c.attach(foreground=True)
assert c.wait_msg("foreground")["idle"] is True
c.type(f"sh {script}\r")
def last():
    return c.messages("foreground")[-1]["a"]
c.wait(lambda: last()["comm"] == script.encode(), what="the script's foreground")
assert last()["idle"] is False, last()
# The shell verdict stays that of the leader (`sh`) where the host lists it.
assert last()["shell"] is not False, last()
assert last()["args"] == f"sh {script}".encode(), last()
c.type(b"\x03")
c.wait(lambda: last()["idle"] is True, what="the idle foreground")
assert last()["comm"] != script.encode(), last()
PY
}

# A program named sudo that starts its command as sudo does: as its child, or
# with `pty` on a second pty under a second sudo process, whose output it
# relays. It waits for a line first, as sudo waits for a password.
@test "foreground: sudo is named by the command that it runs, before the command's output" {
  command -v cc >/dev/null || skip "needs a C compiler for the foreground program"
  cat > "$RT/sudo.c" <<'C'
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
int main(int argc, char **argv) {
  char buf[256];
  if (argc < 3 || read(0, buf, sizeof buf) <= 0) return 1;
  if (!strcmp(argv[1], "pty")) {
    int pty = posix_openpt(O_RDWR | O_NOCTTY);
    if (pty < 0 || grantpt(pty) || unlockpt(pty)) return 1;
    int tty = open(ptsname(pty), O_RDWR | O_NOCTTY);
    if (tty < 0) return 1;
    if (fork()) {
      ssize_t n;
      close(tty);
      while ((n = read(pty, buf, sizeof buf)) > 0)
        if (write(1, buf, n) < 0) break;
      return 0;
    }
    close(pty);
    setsid();
    ioctl(tty, TIOCSCTTY, 0);
    for (int fd = 0; fd < 3; fd++) dup2(tty, fd);
    close(tty);
  }
  if (fork()) { wait(0); return 0; }
  execv(argv[2], argv + 2);
  return 1;
}
C
  cc -D_GNU_SOURCE -o "$RT/sudo" "$RT/sudo.c"
  printf '#include <unistd.h>\nint main(void) { return write(1, "R" "EADY", 5) == 5 ? pause() : 1; }\n' > "$RT/waiter.c"
  cc -o "$RT/waiter" "$RT/waiter.c"
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os
from v2client import BYTES, PANE, Client
rt = os.environ["RT"]
c = Client("s1")
c.attach(foreground=True)
assert c.wait_msg("foreground")["idle"] is True
def last():
    return c.messages("foreground")[-1]["a"]
def base(a):
    return os.path.basename(a["comm"])
for shape in ("child", "pty"):
    line = f"{rt}/sudo {shape} {rt}/waiter"
    c.type(line + "\r")
    c.wait(lambda: base(last()) == b"sudo" and last()["args"] == line.encode(), what=f"{shape}: sudo before its command")
    start = len(c.frames)
    def output():
        return b"".join(v for ch, kind, v in c.frames[start:] if ch == PANE and kind == BYTES)
    c.type(b"\r")
    c.wait(lambda: b"READY" in output(), what=f"{shape}: the command's output")
    # The name goes before the output of the command.
    name, seen = None, b""
    for ch, kind, v in c.frames[start:]:
        if ch != PANE:
            continue
        if kind == BYTES:
            seen += v
            if b"READY" in seen:
                break
        elif v.get("t") == "foreground":
            name = v["a"]
    assert name is not None and base(name) == b"waiter", (shape, name)
    # Only the name changes.
    assert name["idle"] is False and name["args"] == line.encode(), name
    c.type(b"\x03")
    c.wait(lambda: last()["idle"] is True, what=f"{shape}: the idle foreground")
PY
}
