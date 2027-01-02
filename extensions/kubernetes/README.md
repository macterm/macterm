# Kubernetes

Browse a cluster from ⌘P: namespaces, pods, deployments and services. Each one has its own actions: follow logs, open a shell, watch a rollout and forward a port. You can also switch contexts.

While the cluster does not answer, every row except Contexts is muted and says *Cluster unreachable*.

The extension also has a **Pods Not Ready** card for the project screen and Project Insights. It shows the pods of the current context and namespace that are not ready, with the namespace and the phase, and a red dot. A pod that ended with success is not shown. Click a row to open its screen in the palette. Back goes to the list of the card, then to the first screen of the palette. The card refreshes every 60 seconds. When all pods are ready, the card shows "Nothing to show". While the cluster does not answer, it shows "The cluster does not answer". With no `kubectl`, it shows "Needs kubectl".

Needs `kubectl`.

## Screenshots

### Kubernetes

![Kubernetes](screenshots/kubernetes.png)

### Project Screen

![Project Screen](screenshots/project-screen.png)

### Namespaces

![Namespaces](screenshots/namespaces.png)

### Pods

![Pods](screenshots/pods.png)

### Deployments

![Deployments](screenshots/deployments.png)

### Services

![Services](screenshots/services.png)
