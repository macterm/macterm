# macterm VM

A macOS 27.2 guest for the user agent, so UI checks never touch the host's
screen, keyboard or defaults domain.

## Parts

- `~/.local/bin/tart` → `~/.local/share/tart/tart.app` (Tart 2.41.1, from
  `github.com/openai/tart` releases, which `cirruslabs/tart` redirects to;
  Developer ID "Cirrus Labs, Inc. (9M2P8L4D89)", notarized; FSL-1.1-ALv2).
- VM `macterm-base` in `~/.tart/vms`: cloned from
  `ghcr.io/cirruslabs/macos-golden-gate-vanilla:27.2` (macOS 27 = "golden
  gate"). 4 CPU, 8 GB, 50 GB disk, display 1440x900. User `admin`, auto-login,
  ssh on. The image cache was pruned; `tart clone` it again to get a clean
  copy.
- `id_ed25519` here: the VM's own ssh key, in `admin`'s `authorized_keys`.
  `known_hosts` here, not `~/.ssh`.
- `venv/`: Python 3.9 venv with `vncdotool` 1.4.2 (MIT).
- `vnc.py`: screenshots, typing (explicit Shift), key chords (`cmd-` = the `alt` key name), clicks in points.
- `bin/vm` (on PATH as `macterm-vm`): the one command the user agent uses. Two slots (macOS runs at most two macOS guests at once; 2026-11-24). `vm fresh` claims a free slot (a lock in `run/slot-<n>/lock`), clones `macterm-base` to `macterm-run-<n>` with 2 vCPU, 6 GB and a random MAC, and boots it; every later command takes `-s <n>`; `vm -s <n> down` stops and deletes the clone and frees the slot. `vm slots` lists them. A lock whose VM is gone is reclaimed after 3 hours. `install`, `open`, `ssh`, `shot`, `type`, `key`, `click`.
- Verified 2026-11-07: a Debug build installs with `vm install`, starts with `vm open "Macterm Debug"`, runs its zmx shells, takes `vm key cmd-t`, and its own CLI answers over `vm ssh` (`~/Applications/Macterm Debug.app/Contents/Resources/bin/macterm tab list`).

## Use

```sh
tart run macterm-base --no-graphics --vnc-experimental   # in the background
# prints vnc://:<password>@127.0.0.1:<port>; the password changes per run
tart ip macterm-base                                      # e.g. 192.168.64.4
ssh -i ~/.local/share/macterm-vm/id_ed25519 -o IdentitiesOnly=yes \
    -o UserKnownHostsFile=~/.local/share/macterm-vm/known_hosts admin@<ip>
venv/bin/vncdo -s 127.0.0.1::<port> -p <password> capture shot.png   # 2880x1800
tart stop macterm-base
```

For a throwaway run: `tart clone macterm-base run-1`, run it, `tart delete run-1`.

## Traps

- **Shift is dropped.** Tart's VNC server maps each keysym to a key code and
  takes modifiers from the keys that are down, so `vncdo type "A~&"` types
  `a`&7`. Send Shift explicitly (`vnc.py`).
- **Command is the `alt` key name.** `super`, `lsuper`, `rsuper`, `meta`,
  `lmeta` and `hyper` do nothing; `keyDown("alt")` + `n` opened a Terminal
  window.
- **`screencapture` over ssh fails** ("could not create image from display"):
  sshd has no Screen Recording grant. Take screenshots over VNC.
- **ssh right after boot can say "No route to host"** until the guest's
  network is up. Retry after `nc -z <ip> 22` succeeds.
- **No `tart exec`:** the vanilla image has no Tart guest agent.
- Coordinates for `vncdo move` are framebuffer pixels (2x the 1440x900 points).

## Not done yet

- Install the Debug signing identity (`Configs/Local.xcconfig`) and grant
  Macterm Debug its permissions in the guest, then keep that as the base.
- Check whether Apple Intelligence (Explain Output, Insights summaries) runs
  in the guest.
