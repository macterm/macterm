# Tailscale

Connect to your tailnet or disconnect from it, show its status, and switch to a different account. While the tailnet is connected, each device in it is a row, with online devices first. Choose a device to open an ssh session to it. Press ⌥↩ to copy its Tailscale IP.

**Connect** runs `tailscale up` with no flags, so it does not change your settings. It is muted while the tailnet is connected, and **Disconnect** is muted while it is not. The ssh target is the MagicDNS name of the device when MagicDNS is on, else its first Tailscale IP.

Needs `jq` and the Tailscale CLI. The palette is muted when it cannot find the CLI.

## The Tailscale CLI on a Mac

The extension finds the CLI by itself (`bin/tailscale`). It uses the first of these:

1. A `tailscale` command on your `PATH`. These builds give you one:
   - The **Standalone** app (from tailscale.com), after you choose **Install Now** under **CLI integration** in its Settings. This puts the CLI in `/usr/local/bin/tailscale`. It needs macOS 13 or later.
   - The open-source `tailscale` and `tailscaled` from Homebrew.
2. The CLI in the app bundle, `/Applications/Tailscale.app/Contents/MacOS/Tailscale`. The **Mac App Store** app has its CLI only there. The Standalone app has it there too, before you install the CLI. The extension runs it with `TAILSCALE_BE_CLI=1`, so that it acts as the CLI and does not open the app.

A shell alias for `tailscale` does not count, because the palette runs its commands in `sh`.

