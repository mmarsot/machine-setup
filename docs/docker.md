# Docker for your account (rootless)

The `docker` step gives the account that runs `setup.sh`, and so the agents working under it, its own Docker daemon with Compose and Buildx. The daemon runs as that account, not as root.

Why not the `docker` group: its members control the system Docker, which runs as root, so every agent would have administrator rights over the whole computer without a password. Nothing here adds anyone to that group. A system Docker that is already installed, and whoever uses it, keep working as before.

```mermaid
flowchart LR
  A[docker command in any shell] -->|context "rootless"| R[your daemon<br>user service docker.service]
  S[root, docker group] --> D[system daemon<br>/var/run/docker.sock]
```

## Set it up

On a fresh machine it is one of the questions `setup.sh` asks. On a machine that is already set up:

```sh
./setup.sh --only apt-prereqs,docker
```

or the two halves by hand:

| Command | Runs as | Does |
|---|---|---|
| `sudo ./sudo/install-docker.sh` | root | installs the missing Ubuntu packages, gives the account subordinate user ids and lets its services run without a login |
| `./scripts/setup-rootless-docker.sh` | you | writes and starts the user service, then makes the `rootless` docker context the default |

Both are safe to run again. The root script never upgrades or removes a package, so it does not restart a system Docker. It does nothing on a machine with Docker from download.docker.com (`docker-ce`).

Ubuntu 26.04 lets only listed programs create the private namespace this needs. Its `apparmor` package already lists `rootlesskit`, so no system-wide security setting changes.

## Using it

`docker`, `docker compose` and `docker buildx` use it at once, also from programs that were already running: they read the context from `~/.docker` on every call.

Tools that do not read docker contexts, such as the Python `docker` library (`docker.from_env()`) and tools built on it, need the address of the socket:

```sh
DOCKER_HOST=unix://$XDG_RUNTIME_DIR/docker.sock your-command
```

It is not set for every shell, because `DOCKER_HOST` overrides whatever context you choose.

- `systemctl --user status docker`, `systemctl --user restart docker`, `journalctl --user -u docker` manage the daemon.
- A published port (`-p 8080:80`) listens on this computer only (`127.0.0.1`), from `~/.config/docker/daemon.json`. Writing an address (`-p 0.0.0.0:8080:80`) opens it to the network.
- Ports below 1024 cannot be published.
- A container can read whatever you mount into it, and your account can mount anything it can read. Mount project folders, never your home folder or a folder holding secrets.
- Images, containers and volumes live in `~/.local/share/docker`, apart from the system Docker's.

## Undo

```sh
systemctl --user disable --now docker.service
docker context use default && docker context rm rootless
rm ~/.config/systemd/user/docker.service ~/.config/docker/daemon.json
systemctl --user daemon-reload
rootlesskit rm -rf ~/.local/share/docker      # deletes your images, containers and volumes
rm -f ~/.local/state/machine-setup/done/docker
sudo apt remove docker-compose-v2 rootlesskit slirp4netns
```

Keep `docker.io` and `docker-buildx` if a system Docker was there before (a CI runner, for example).
