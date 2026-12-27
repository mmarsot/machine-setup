# A pretend machine for the Docker tests: every system command the two Docker
# scripts call is a small fake that logs itself to $calls and keeps its state in
# $state. Sourced by tests/test-docker-*.sh. Nothing real is read or changed.
# The single quotes are deliberate: the text is the body of a fake program.
# shellcheck shell=bash disable=SC2016,SC2034 # out and rc are read by the tests

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
calls="$work/calls"

# fake NAME BODY: a command that logs "NAME ARGS" and then runs BODY.
fake() {
  { printf '#!/usr/bin/env bash\necho "%s $*" >> "$calls"\n' "$1"; printf '%s\n' "$2"; } > "$work/bin/$1"
  chmod +x "$work/bin/$1"
}

# new_machine: empty fake state, and a PATH holding only the fakes and the basic
# tools, so a Docker really installed here cannot leak into a test.
new_machine() {
  rm -rf "${work:?}"/*
  mkdir -p "$work/bin" "$work/tools" "$work/state" "$work/home" "$work/etc" "$work/systemd" "$work/run"
  : > "$calls"
  local tool
  for tool in bash env cat grep awk dirname mkdir chmod install mktemp rm; do
    ln -s "$(command -v "$tool")" "$work/tools/$tool"
  done
}

calls_made() { cat "$calls"; }
forget_calls() { : > "$calls"; }

# run_on_machine [VAR=value...] COMMAND: output in $out, exit status in $rc.
run_on_machine() {
  out="$(env -i PATH="$work/bin:$work/tools" HOME="$work/home" calls="$calls" state="$work/state" "$@" 2>&1)"
  rc=$?
}
