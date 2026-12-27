#!/usr/bin/env bash
# scripts/setup-rootless-docker.sh, the account half of the docker step, run on a
# pretend machine (tests/fake-docker-machine.sh).
# The single quotes are deliberate: the text is the body of a fake program.
# shellcheck disable=SC2016,SC2154 # $out and $rc are set by run_on_machine
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=tests/lib.sh
. "$REPO_ROOT/tests/lib.sh"
# shellcheck source=tests/fake-docker-machine.sh
. "$REPO_ROOT/tests/fake-docker-machine.sh"

echo "docker account setup"
script="$REPO_ROOT/scripts/setup-rootless-docker.sh"

account_machine() {
  new_machine
  fake id 'echo 1000'
  local program
  for program in dockerd dockerd-rootless.sh rootlesskit slirp4netns newuidmap; do fake "$program" ':'; done
  fake systemctl '
    case "$2" in
      show-environment|daemon-reload) ;;
      is-enabled) [ -e "$state/enabled" ] ;;
      is-active) [ -e "$state/active" ] ;;
      enable) : > "$state/enabled" ;;
      start|restart) : > "$state/active" ;;
    esac'
  fake docker '
    [ -z "${DOCKER_HOST:-}${DOCKER_CONTEXT:-}" ] || { echo "override leaked" >&2; exit 1; }
    case "$*" in
      "compose version") ;;
      "context inspect rootless") [ -e "$state/context" ] ;;
      "context create rootless "*) : > "$state/context" ;;
      "context show") cat "$state/current" 2>/dev/null || echo default ;;
      "context use "*) echo "$3" > "$state/current" ;;
      "--context rootless info "*) echo "[name=seccomp name=rootless]" ;;
    esac'
}
setup() { run_on_machine XDG_RUNTIME_DIR="$work/run" DOCKER_HOST=unix:///elsewhere "$script" "$@"; }
unit() { cat "$work/home/.config/systemd/user/docker.service"; }
daemon_json() { printf '%s' "$work/home/.config/docker/daemon.json"; }

# Protects: a fresh account ends with a running, enabled, default rootless Docker.
account_machine
setup --check
assert_eq "--check fails before setup" "$rc" "1"
setup
assert_eq "setup succeeds" "$rc" "0"
assert_contains "the service runs the rootless launcher" "$(unit)" "ExecStart=$work/bin/dockerd-rootless.sh"
assert_contains "the service is enabled" "$(calls_made)" "systemctl --user enable docker.service"
assert_contains "the service is started" "$(calls_made)" "systemctl --user start docker.service"
assert_contains "the context points at the account's socket" "$(calls_made)" "host=unix://$work/run/docker.sock"
assert_contains "docker uses it by default" "$(calls_made)" "docker context use rootless"
assert_contains "published ports stay on this computer" "$(cat "$(daemon_json)")" '"ip": "127.0.0.1"'
assert_eq "daemon.json is private" "$(stat -c %a "$(daemon_json)")" "600"
assert_contains "tools without context support are told what to set" "$out" "DOCKER_HOST=unix://$work/run/docker.sock"
setup --check
assert_eq "--check succeeds after setup" "$rc" "0"

# Protects: running it twice changes nothing and interrupts no container.
forget_calls
setup
assert_eq "a second run succeeds" "$rc" "0"
for change in "enable docker" "start docker" "restart docker" "daemon-reload" "context create" "context use"; do
  assert_not_contains "a second run does not: $change" "$(calls_made)" "$change"
done

# Protects: the owner's own settings are never overwritten.
account_machine
mkdir -p "$work/home/.config/docker" "$work/home/.config/systemd/user"
echo '{"debug": true}' > "$(daemon_json)"
echo "[Service]" > "$work/home/.config/systemd/user/docker.service"
echo other > "$work/state/current"
setup
assert_eq "setup succeeds beside the owner's files" "$rc" "0"
assert_eq "an existing daemon.json is kept" "$(cat "$(daemon_json)")" '{"debug": true}'
assert_eq "a service written by someone else is kept" "$(unit)" "[Service]"
assert_eq "a context the owner chose stays current" "$(cat "$work/state/current")" "other"

# Protects: a machine without a user session is a skip, not a half setup.
account_machine
fake systemctl 'exit 1'
setup
assert_eq "no systemd user session is a skip" "$rc" "11"
assert_eq "and nothing is written" "$(test -e "$work/home/.config" && echo yes || echo no)" "no"

# Protects: missing packages and a blocked namespace are explained, not worked around.
account_machine
rm "$work/bin/rootlesskit"
setup
assert_contains "a missing package names the root script" "$out" "sudo $REPO_ROOT/sudo/install-docker.sh"
account_machine
fake rootlesskit 'exit 1'
setup
assert_contains "a blocked namespace points at AppArmor" "$out" "/etc/apparmor.d/rootlesskit"
assert_eq "and nothing is started" "$(grep -c 'systemctl --user start' "$calls")" "0"

finish
