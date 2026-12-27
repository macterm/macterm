# System helpers

This file loads when you work in `Macterm/System/`. The root `AGENTS.md` has the build, the architecture and the conventions.

- `Macterm/Persistence/`: `V1TabsFile` (v1's snapshots, `V1TabsStore`), `ProjectStore`, `FileStorage`, `ProjectFile` and `ProjectFileStore` (`~/.config/macterm/projects/`), `LayoutFileService`, `LayoutBuilder`, `LayoutSerializer` and `LayoutReconciler`, `LayoutFile` (only in memory), `PinnedLayoutStore`, `WidgetLayoutStore`, and `PasswordStore` (Keychain and `PasswordVault`).
- `Macterm/System/`
  - `ProcessInspector` (foreground pid → `runningCommand`, `runningShell` and `runningProcessName`).
  - `SessionClient` (the session paths of the panes, injectable), `ZmxRefreshGate`.
  - `SSHWrapper` (the Zig `macterm ssh` has the same rules, `server/src/cli/fixtures/ssh.json`).
  - `ProcessLocale`, `FullDiskAccess`, `SecureInput`.
  - `NativeDesktopWidgets`: the frames of the system desktop widgets, from the window list.
  - `PasswordAuthenticator`.
  - `OnDeviceModel`: Apple's on-device model (FoundationModels), for Explain Output.
  - `ProcessRunner`: runs a short process to its exit and collects its output (Git reads, ssh commands).
  - `ObjCExceptionCatcher`: a trampoline with `@try` and `@catch`. AppKit raises ObjC exceptions that Swift cannot catch.
  - **The samplers of the built-in cards** (design 021 §3, `SystemSamplers`): `CPUReader`, `MemoryReader` and `NetworkReader` every 2 s, `DiskReader` every 30 s, `PortReader` every 5 s. The CPU, Memory, Network, Disk and Ports cards use them (`Macterm/Views/AGENTS.md`).
    - **One sampler for each reading, for the whole app** (`SystemSampler`). Disk has one for each volume of this Mac (`DiskReader.volume`), and one for each folder on a host. Ports has one for each project. Two cards of one reading read the system once.
    - **A sampler runs only while it has a user** (`SystemSampler.use`, or `acquire` and `release`): a card on a visible screen, or an open preview of the gallery. The first user starts it, and the last user stops it.
    - **The run gate is the one of extension cards** (`CardRunGate`): Macterm is the active app and the window is on screen. `ExtensionCardSchedule` and each user of a sampler ask it. Do not copy it. With every gate closed, the sampler waits for `CardRunGate.openingNotifications`, with no timer. With no user, it has no task.
    - **A pause leaves a gap, never a guess** (`SampleHistory`). The history holds the samples of the last 2 minutes, at most 60, each with its time, in memory only. The sampler marks the first sample after a pause and after a read with no value, and a chart breaks there (`SampleHistory.segments`). A step longer than 2.5 intervals is also a gap, but a late tick is not.
    - A difference (CPU, network) gives no value for its first read. After a pause, the sampler resets the reader (`SystemReader.reset`) and drops the samples older than 2 minutes. A counter that goes down gives no value for that step, except a wrap of the network bytes (below).
    - **Disk always gives a reading** (`DiskReader.Reading`): the space, or why there is none, which the card shows. On a host, it runs `HostCommands.diskProbeScript` (`df -Pk`) through the server (`RemoteHosts.run`), so it never asks for a login. A local read first clears the values that the URL keeps, because off the main actor a second read gave the old space. The space for important use is 0 on some volumes (ExFAT), and the plain free space then takes its place.
    - The CPU card has no list of processes (Ethan, UI review 1124).
    - **Ports reads the TCP listeners of the processes under the shells of a project's panes** (`PortScan`, issue 1077). It reads the process table one time (`KERN_PROC_ALL`), goes down from each shell (`ProcessInspector.rootPID`), and stops at the shell of another project's pane. One read has a limit of `PortScan.maximumProcesses` and `PortScan.maximumSockets`: at the limit it costs less than 10 ms of CPU. The port of a server of another user (`sudo`) and of a daemon that left its shell does not show. Never run `lsof` or `sudo` for it.
    - **Network counts each byte one time** (issue 1294): only the interfaces that `SCNetworkInterfaceCopyAll` lists, less the bridges, bonds and VLANs (`NetworkReader.Listed.isMadeOfOthers`). The peer-to-peer Wi-Fi of AirDrop counts too (`NetworkReader.isPeerToPeer`). A VPN tunnel and the bridge and `vmenet` of a VM do not count, so the traffic between the Mac and its own VM does not count. The list is read at the first read, after a reset, and when an interface that was not up comes up, never at each read. An empty list gives no value.
    - Network reads the counters of `NET_RT_IFLIST2`. **An app gets them cut to 32 bits**, so `NetworkReader` counts through a wrap in a step of up to `NetworkReader.wrapWindow`. A byte counter that went down while the packets went up wrapped. An interface whose packets went down started again, and is not counted in that step. `ifi_lastchange` is no sign of a restart: it changes each second under traffic (UI reviews 1281 and 1284).
