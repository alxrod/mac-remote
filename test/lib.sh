# Shared by the shell tests: check() and the seal. Sourced, not run.
#
# The seal: each test gets a scratch HOME and XDG dirs, no Wayland, Hyprland or D-Bus variables,
# and a PATH of the fakes (test/fakes), then guards, then the real PATH. A guard stands in for
# every real command the code must never reach (omarchy*, hypr*, systemctl, tailscale, any
# viewer, the keyring...): it refuses to run and leaves a note in $GUARD/unexpected, which each
# test script checks at the end.
# shellcheck shell=bash disable=SC2016

test_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC2034 # used by the scripts that source this
repo=$(cd "$test_dir/.." && pwd)
fakes=$test_dir/fakes

passed=0
failed=0
check() { # description, command...
  local what=$1
  shift
  if "$@"; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL: $what"; fi
}
has() { grep -qF -- "$1" "$2" 2>/dev/null; } # has TEXT FILE
lacks() { ! grep -qF -- "$1" "$2" 2>/dev/null; }
exists() { [[ -e $1 ]]; }
missing() { [[ ! -e $1 && ! -L $1 ]]; }
no_file() { [[ ! -e $1 ]]; }
same() { cmp -s "$1" "$2"; }
eq() { [[ $1 == "$2" ]]; }

scratch=()
trap 'chmod -R u+rwx "${scratch[@]}" 2>/dev/null; rm -rf "${scratch[@]}"' EXIT

GUARD=$(mktemp -d)
scratch+=("$GUARD")
printf '#!/bin/sh\necho "${0##*/} $*" >>"%s/unexpected"\necho "sealed test: the real ${0##*/} is blocked" >&2\nexit 97\n' \
  "$GUARD" >"$GUARD/.guard"
chmod +x "$GUARD/.guard"
guarded=(systemctl tailscale secret-tool notify-send makoctl openssc mac-connect mac-remote hyprctl
  Hyprland hyprpm quickshell qs remmina xfreerdp xfreerdp3 wlfreerdp sdl-freerdp vncviewer
  sudo pkexec pacman makepkg cargo setsid)
IFS=: read -ra path_dirs <<<"$PATH"
for d in "${path_dirs[@]}"; do
  for f in "$d"/omarchy* "$d"/hypr* "$d"/tailscale*; do
    [[ -x $f && ! -d $f ]] && guarded+=("${f##*/}")
  done
done
for name in "${guarded[@]}"; do
  [[ -e $GUARD/$name ]] || ln -s .guard "$GUARD/$name"
done
REAL_PATH=$PATH
unset HYPRLAND_INSTANCE_SIGNATURE WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS
unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_DATA_HOME XDG_CACHE_HOME

# seal: a fresh $FAKE dir and HOME, sealed PATH and environment. Sets FAKE and HOME.
seal() {
  FAKE=$(mktemp -d)
  scratch+=("$FAKE")
  export FAKE HOME=$FAKE/home XDG_RUNTIME_DIR=$FAKE/run USER=alice TMPDIR=$FAKE/tmp
  export PATH=$fakes:$GUARD:$REAL_PATH
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$TMPDIR"
  : >"$FAKE/calls"
}

# finish: the guard check, the totals, and the exit status.
finish() {
  check "no real desktop or system command was reached" no_file "$GUARD/unexpected"
  [[ ! -e $GUARD/unexpected ]] || sed 's/^/  reached: /' "$GUARD/unexpected"
  echo "passed=$passed failed=$failed"
  ((failed == 0))
}
