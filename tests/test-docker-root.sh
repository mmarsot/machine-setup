#!/usr/bin/env bash
# sudo/install-docker.sh, the root half of the docker step, run on a pretend
# machine (tests/fake-docker-machine.sh): no root, apt or real /etc involved.
# The single quotes are deliberate: the text is the body of a fake program.
# shellcheck disable=SC2016,SC2154 # $out and $rc are set by run_on_machine
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=tests/lib.sh
. "$REPO_ROOT/tests/lib.sh"
# shellcheck source=tests/fake-docker-machine.sh
. "$REPO_ROOT/tests/fake-docker-machine.sh"

echo "docker root script"
script="$REPO_ROOT/sudo/install-docker.sh"

# root_machine PACKAGE...: a machine that already has these packages.
root_machine() {
  new_machine
  local package
  for package in "$@"; do : > "$work/state/pkg-$package"; done
  printf 'other:100000:65536\nrunner:165536:65536\n' > "$work/etc/subuid"
  cat "$work/etc/subuid" > "$work/etc/subgid"
  fake id 'case "$*" in -u) echo 0 ;; *) echo 1000 ;; esac'
  fake dpkg-query '[ -e "$state/pkg-${*: -1}" ] && printf "install ok installed"'
  fake apt-get '
    echo "needrestart=${NEEDRESTART_SUSPEND:-unset}" >> "$calls"
    for arg in "$@"; do case "$arg" in -*|install|update) ;; *) : > "$state/pkg-$arg" ;; esac; done'
  fake usermod '
    case "$1" in --add-subuids) f=subuid ;; --add-subgids) f=subgid ;; *) exit 1 ;; esac
    echo "$3:${2%-*}:65536" >> "$state/../etc/$f"'
  fake loginctl '
    case "$1" in
      show-user) if [ -e "$state/linger" ]; then echo yes; else echo no; fi ;;
      enable-linger) : > "$state/linger" ;;
    esac'
}
install_docker() { run_on_machine MS_ETC_DIR="$work/etc" MS_SYSTEMD_DIR="$work/systemd" "$script" "$@"; }

# Protects: only what is missing is installed, without touching the system Docker.
root_machine docker.io docker-buildx uidmap dbus-user-session
install_docker captain
assert_eq "it succeeds beside an installed docker.io" "$rc" "0"
assert_contains "only the missing packages are installed" "$(calls_made)" \
  "apt-get install -y --no-install-recommends --no-upgrade --no-remove docker-compose-v2 rootlesskit slirp4netns"
assert_contains "no running service is restarted" "$(calls_made)" "needrestart=1"
assert_contains "the account gets the next free ids" "$(cat "$work/etc/subuid")" "captain:231072:65536"
assert_contains "for groups too" "$(cat "$work/etc/subgid")" "captain:231072:65536"
assert_contains "the account's services run without a login" "$(calls_made)" "loginctl enable-linger captain"
assert_not_contains "nobody joins the docker group" "$(calls_made)" "usermod -a"

# Protects: running it twice changes nothing.
forget_calls
install_docker captain
assert_eq "a second run succeeds" "$rc" "0"
for change in apt-get usermod enable-linger; do
  assert_not_contains "a second run does not call $change" "$(calls_made)" "$change"
done

# Protects: a fresh machine gets everything.
root_machine
install_docker captain
assert_contains "a fresh machine gets Docker too" "$(calls_made)" \
  "docker.io docker-buildx docker-compose-v2 rootlesskit slirp4netns uidmap dbus-user-session"

# Protects: upstream's Docker is never mixed with Ubuntu's.
root_machine docker-ce
install_docker captain
assert_eq "docker-ce is a skip" "$rc" "10"
assert_not_contains "and nothing is installed" "$(calls_made)" "apt-get"

# Protects: the daemon is never set up for root or for nobody.
root_machine
install_docker
assert_eq "an account is required" "$rc" "1"
install_docker root
assert_eq "root is refused as the account" "$rc" "1"
assert_not_contains "nothing is installed then" "$(calls_made)" "apt-get"
fake id 'echo 1000'
install_docker captain
assert_contains "it refuses to run without root" "$out" "must run as root"

finish
