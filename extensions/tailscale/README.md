# Tailscale

Connect to your tailnet or disconnect from it, show its status, and switch to a different account. While the tailnet is connected, each device in it is a row, with online devices first. Select a device to open an ssh session to it. Press ⌥↩ to copy its Tailscale IP.

**Connect** runs `tailscale up` with no flags, so it does not change your settings. **Connect** is muted while the tailnet is connected. **Disconnect** is muted while the tailnet is not connected.

The ssh target is the MagicDNS name of the device when MagicDNS is on. Else it is the first Tailscale IP of the device.

Needs `jq`, `ssh` and the Tailscale CLI. The palette is muted when Tailscale is not running or the extension cannot find the CLI.

Use the palette in a local project. In a remote project, the commands run on the host, and the host does not have the folder of the extension.

## The Tailscale CLI on a Mac

The extension finds the CLI itself (`bin/tailscale`). It uses the first of these:

1. A `tailscale` command on your `PATH`. These builds give you one:
   - The **Standalone** app (from tailscale.com), after you select **Install Now** under **CLI integration** in its Settings. This puts the CLI in `/usr/local/bin/tailscale`. The Tailscale docs say that this needs macOS 13 or later.
   - The open-source `tailscale` and `tailscaled` from Homebrew.
2. The CLI in the app bundle, `/Applications/Tailscale.app/Contents/MacOS/Tailscale`. The Tailscale docs say that the **Mac App Store** app has its CLI only there. The Standalone app also has it there, before you install the CLI. The extension runs it with `TAILSCALE_BE_CLI=1`. With this variable, the binary starts as the CLI, not as the app.

A shell alias for `tailscale` does not work, because the palette runs its commands in `sh`.

**Switch Account** needs Tailscale 1.96 or later (`tailscale switch --list --json`).

## Screenshots

The screenshots show a stub CLI with sample devices and accounts, not a real tailnet.

### Tailscale

![Tailscale](screenshots/tailscale.png)

### Switch Account

![Switch Account](screenshots/switch-account.png)
