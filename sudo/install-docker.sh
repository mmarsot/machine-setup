#!/usr/bin/env bash
# The root half of the docker step: install what rootless Docker needs from
# Ubuntu, give the account its subordinate ids and let its services run without a
# login. The account's own daemon is started afterwards, without root, by
# scripts/setup-rootless-docker.sh.
#
# Nobody is added to the docker group: its members get root on the whole machine
# without a password.
#
#   sudo sudo/install-docker.sh [account]     default account: whoever ran sudo
#   exit 10: Docker from download.docker.com is installed; nothing was changed
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=sudo/_common.sh
. "$here/_common.sh"
require_root
require_ubuntu

# The two folders are variables only so that the tests can point elsewhere.
etc="${MS_ETC_DIR:-/etc}"
systemd_dir="${MS_SYSTEMD_DIR:-/run/systemd/system}"

account="${1:-${SUDO_USER:-}}"
if [ -z "$account" ] || [ "$account" = root ]; then
  echo "$0: name the account that will use Docker: sudo $0 <account>" >&2
  exit 1
fi

installed() { [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]; }

# Upstream's packages and Ubuntu's own the same files, so they cannot be mixed.
if installed docker-ce; then
  echo "Docker from download.docker.com (docker-ce) is installed; this script only supports Ubuntu's docker.io. Nothing was changed."
  exit 10
fi

# rootlesskit makes the private namespace (Ubuntu's apparmor package already
# allows that for this one program), slirp4netns gives containers a network,
# uidmap maps their user ids.
missing=()
for package in docker.io docker-buildx docker-compose-v2 rootlesskit slirp4netns uidmap dbus-user-session; do
  installed "$package" || missing+=("$package")
done

if [ "${#missing[@]}" -gt 0 ]; then
  echo "Installing: ${missing[*]}"
  # needrestart would restart services that may be in the middle of work.
  export NEEDRESTART_SUSPEND=1
  apt-get update
  # Never upgrade or remove: that would restart a system Docker that is in use.
  apt_install --no-upgrade --no-remove "${missing[@]}"
else
  echo "All Docker packages are already installed"
fi

# A rootless container needs a block of ids of its own. Accounts made by adduser
# have one; otherwise take the first block after every block already handed out.
account_id="$(id -u "$account")"
for kind in uid gid; do
  file="$etc/sub$kind"
  if grep -qE "^($account|$account_id):" "$file" 2>/dev/null; then continue; fi
  first="$(awk -F: 'BEGIN { next_free = 100000 } $2 + $3 > next_free { next_free = $2 + $3 } END { print next_free }' "$file" 2>/dev/null || echo 100000)"
  echo "Giving $account a range of sub${kind}s from $first"
  usermod "--add-sub${kind}s" "$first-$((first + 65535))" "$account"
done

# Lingering keeps the account's services, its Docker among them, running after
# logout and starts them at boot.
if [ -d "$systemd_dir" ] && [ "$(loginctl show-user "$account" -p Linger --value 2>/dev/null)" != yes ]; then
  echo "Letting $account's services run without a login"
  loginctl enable-linger "$account"
fi

echo "Docker packages are ready for $account"
