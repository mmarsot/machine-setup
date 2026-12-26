#!/usr/bin/env bash
# The account half of the docker step: run a rootless Docker daemon as a user
# service, beside any system Docker, and make it the default for the docker
# command. Needs no root; sudo/install-docker.sh installs the packages first.
# Safe to run again: it only changes what is missing.
#
#   scripts/setup-rootless-docker.sh           set it up
#   scripts/setup-rootless-docker.sh --check   exit 0 if it is already set up
#   exit 11: this shell has no systemd user session, so nothing was set up
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
unit_file="$config_home/systemd/user/docker.service"
daemon_config="$config_home/docker/daemon.json"
# Where the user's runtime files live; agent shells do not always set it.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
socket="unix://$XDG_RUNTIME_DIR/docker.sock"
marker="# Written by machine-setup (scripts/setup-rootless-docker.sh)."

fail() { echo "machine-setup: $*" >&2; exit 1; }

# The docker command without the variables that would override the context.
docker_cli() { env -u DOCKER_HOST -u DOCKER_CONTEXT docker "$@"; }

# Ubuntu's docker.io keeps the rootless launcher off the PATH.
find_launcher() {
  command -v dockerd-rootless.sh 2>/dev/null && return 0
  local ubuntu=/usr/share/docker.io/contrib/dockerd-rootless.sh
  [ -x "$ubuntu" ] && echo "$ubuntu"
}

is_set_up() {
  command -v rootlesskit >/dev/null 2>&1 &&
    command -v docker >/dev/null 2>&1 &&
    docker_cli compose version >/dev/null 2>&1 &&
    systemctl --user is-enabled docker.service >/dev/null 2>&1 &&
    systemctl --user is-active docker.service >/dev/null 2>&1 &&
    [ "$(docker_cli context show 2>/dev/null)" = rootless ]
}

# The same service upstream's dockerd-rootless-setuptool.sh writes. That tool is
# not used: it expects the docker command next to the launcher, which Ubuntu's
# package does not do.
unit_text() {
  local launcher="$1"
  cat <<EOF
$marker
[Unit]
Description=Docker Application Container Engine (Rootless)
Documentation=https://docs.docker.com/go/rootless/
Requires=dbus.socket

[Service]
Environment=PATH=$(dirname "$launcher"):/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=$launcher
ExecReload=/bin/kill -s HUP \$MAINPID
TimeoutStartSec=120
RestartSec=2
Restart=always
StartLimitBurst=3
StartLimitInterval=60s
LimitNOFILE=infinity
LimitNPROC=infinity
LimitCORE=infinity
TasksMax=infinity
Delegate=yes
Type=notify
NotifyAccess=all
KillMode=mixed

[Install]
WantedBy=default.target
EOF
}

# Sets changed=1 when the service or its settings were written.
write_files() {
  local launcher="$1" wanted
  wanted="$(unit_text "$launcher")"
  if [ -e "$unit_file" ] && ! grep -qF "$marker" "$unit_file"; then
    echo "Keeping your own $unit_file (not written by machine-setup)"
  elif [ "$(cat "$unit_file" 2>/dev/null)" != "$wanted" ]; then
    echo "Writing $unit_file"
    mkdir -p "$(dirname "$unit_file")"
    printf '%s\n' "$wanted" > "$unit_file"
    changed=1
  fi
  # Published ports listen on this computer only, never on the network. An
  # existing daemon.json is yours and is left alone.
  if [ ! -e "$daemon_config" ]; then
    echo "Writing $daemon_config"
    bash "$repo/scripts/seed-file.sh" copy "$daemon_config" "$repo/config/docker/daemon.json"
    changed=1
  fi
}

start_service() {
  if [ "$changed" = 1 ]; then systemctl --user daemon-reload; fi
  systemctl --user is-enabled docker.service >/dev/null 2>&1 || systemctl --user enable docker.service
  if ! systemctl --user is-active docker.service >/dev/null 2>&1; then
    systemctl --user start docker.service ||
      fail "Docker did not start; see: journalctl --user -u docker.service -n 30"
  elif [ "$changed" = 1 ]; then
    systemctl --user restart docker.service
  fi
}

# A context is a setting in ~/.docker that every new docker command reads, so
# programs that are already running reach this daemon without a restart.
use_context() {
  if ! docker_cli context inspect rootless >/dev/null 2>&1; then
    docker_cli context create rootless --docker "host=$socket" \
      --description "Rootless Docker of this account" >/dev/null
  fi
  local current
  current="$(docker_cli context show)"
  case "$current" in
    rootless) ;;
    default) docker_cli context use rootless >/dev/null; echo "docker now uses the rootless context" ;;
    *) echo "Keeping your docker context \"$current\"; to use this Docker: docker context use rootless" ;;
  esac
}

main() {
  if [ "${1:-}" = --check ]; then is_set_up; return; fi
  [ "$(id -u)" -ne 0 ] || fail "run as the account that will use Docker, not as root"

  if ! systemctl --user show-environment >/dev/null 2>&1; then
    echo "No systemd user session here; run scripts/setup-rootless-docker.sh later from a desktop session."
    exit 11
  fi
  local launcher program
  for program in docker dockerd rootlesskit slirp4netns newuidmap; do
    command -v "$program" >/dev/null 2>&1 || fail "$program is missing; first run: sudo $repo/sudo/install-docker.sh"
  done
  launcher="$(find_launcher)" || fail "dockerd-rootless.sh is missing; first run: sudo $repo/sudo/install-docker.sh"
  rootlesskit true ||
    fail "rootlesskit cannot create a user namespace. Ubuntu allows it through /etc/apparmor.d/rootlesskit (package apparmor); check that the file exists and is loaded. Do not switch the restriction off for every program."

  changed=0
  write_files "$launcher"
  start_service
  use_context
  docker_cli --context rootless info --format '{{.SecurityOptions}}' | grep -q rootless ||
    fail "the daemon on $socket does not answer as a rootless Docker"

  echo "Rootless Docker is running. Programs that ignore docker contexts need: DOCKER_HOST=$socket"
  if [ -n "${DOCKER_HOST:-}${DOCKER_CONTEXT:-}" ]; then
    echo "warning: DOCKER_HOST or DOCKER_CONTEXT is set in this shell and overrides the context" >&2
  fi
}

main "$@"
