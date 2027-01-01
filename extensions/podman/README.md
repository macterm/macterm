# Podman

Browse the running containers by name, image or status. Follow the logs of a container, open a shell in it, or stop it. The logs and the shell open in a split.

The palette is muted while Podman is not running. On macOS, start the Podman machine first (`podman machine start`).

The extension also has a **Containers** card for the project screen and Project Insights. It shows the running containers, with the image and the status. A yellow dot shows a container that restarts or is unhealthy. Click a row to open its screen in the palette. Back goes to the first screen of the palette, which lists the same items and more. The card refreshes every 60 seconds. With no container running, the card shows "Nothing to show". While Podman is not running or not installed, it shows "Podman is not running".

Needs `podman`.

## Screenshots

### Podman

![Podman](screenshots/podman.png)

### Project Screen

![Project Screen](screenshots/project-screen.png)

### Container

![Container](screenshots/container.png)
