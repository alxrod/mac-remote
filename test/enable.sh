#!/usr/bin/env bash
# Tests for `mac-remote enable | disable | status`, sealed (see lib.sh): a scratch HOME, a scratch
# copy of the package's shared files, and fake omarchy, omarchy-shell and hyprctl. Nothing
# touches the real desktop or config.
# Single-quoted $... below is meant for the inner shell or for grep, not this one.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# new_sandbox: a fresh seal, the package's shared files in $share (MAC_REMOTE_SHARE), a fake
# openssc where the package puts it, and the paths enable writes to.
new_sandbox() {
  seal
  unset FAKE_ENABLE_FAILS FAKE_HYPRCTL FAKE_SHELL
  share=$FAKE/usr/share/mac-remote
  mkdir -p "$share" "$FAKE/usr/lib/mac-remote"
  cp "$repo/hypr/mac-remote.lua" "$share/mac-remote.lua"
  cp -r "$repo/plugin" "$share/plugin"
  cp "$fakes/openssc" "$FAKE/usr/lib/mac-remote/openssc"
  export MAC_REMOTE_SHARE=$share MAC_REMOTE_OPENSSC=$FAKE/usr/lib/mac-remote/openssc

  stub=$HOME/.local/state/omarchy/toggles/hypr/mac-remote.lua
  menu=$HOME/.config/omarchy/extensions/omarchy-menu.jsonc
  plugin=$HOME/.config/omarchy/plugins/mac-remote.controls
  hypr=$HOME/.config/hypr/hyprland.lua
  macs=$HOME/.config/mac-remote/macs.json
  mkdir -p "$(dirname "$hypr")"
  printf '%s\n' '-- my hyprland config' 'require("default.hypr.toggles")' >"$hypr"
  cp "$hypr" "$FAKE/hypr.orig"
}
mr() { "$repo/bin/mac-remote" "$@" >"$FAKE/out" 2>&1; }
enable_ok() { mr enable || { echo "mac-remote enable failed:"; cat "$FAKE/out"; return 1; }; }
fails() { ! "$@" >/dev/null 2>&1; }
n_calls() { grep -c -- "^$1\$" "$FAKE/calls" 2>/dev/null || true; } # n_calls "exact call line"
not_newer() { [[ ! $1 -nt $2 ]]; }
no_symlinks() { [[ -z $(find "$1" -type l) ]]; }
regular_file() { [[ -f $1 && ! -L $1 ]]; }
# lua_stub EXPECTED: run the stub in Lua; the probe module in $share counts its loads.
lua_stub() { [[ $(lua - "$stub" <<<'dofile(arg[1]); print(probe_loads or 0)') == "$1" ]]; }
row='  "remote": {"icon":"","label":"Remote","description":"Connect to a Mac","action":"mac-connect pick"},'
# shellcheck disable=SC2016
mark='  // mac-remote: added by `mac-remote enable`, removed by `mac-remote disable`'

# A first enable onto a lived-in config, then a second one ------------------------------------
new_sandbox
mkdir -p "$(dirname "$menu")"
cat >"$menu" <<'EOF'
// my menu entries
{
  // a comment
  "trigger": {"label": "Mine", "action": "true"},
  "other": {"label": "Other", "action": "true"},
}
EOF
cp "$menu" "$FAKE/menu.orig"
mkdir -p "$(dirname "$macs")"
echo '[{"name":"Studio","host":"100.64.0.10","user":"alice"}]' >"$macs"
cp "$macs" "$FAKE/macs.orig"

check "status before enable succeeds" mr status
check "status before enable: package installed" has "package:      yes" "$FAKE/out"
check "status before enable: not loaded in Hyprland" has "hyprland:     no" "$FAKE/out"
check "status before enable: no menu row" has "menu row:     no" "$FAKE/out"
check "status before enable: no plugin" has "shell plugin: missing" "$FAKE/out"
check "status counts the saved Macs" has "macs:         1 saved" "$FAKE/out"

check "first enable succeeds" enable_ok
check "the stub is in Omarchy's toggles folder" regular_file "$stub"
check "the stub loads the packaged module" has "local module = [==[$share/mac-remote.lua]==]" "$stub"
check "the stub only loads the module when it exists" has 'if file then' "$stub"
check "the stub is readable by Hyprland" test -n "$(find "$stub" -perm 0644)"
check "hyprland.lua is not touched" same "$hypr" "$FAKE/hypr.orig"
check "no require line is added anywhere" lacks 'require("hypr.mac-remote")' "$hypr"
for f in manifest.json Controls.qml Pill.qml; do
  check "plugin file $f is copied" same "$repo/plugin/$f" "$plugin/$f"
done
check "the plugin is a copy, not a symlink" no_symlinks "$HOME/.config/omarchy/plugins"
check "plugins are rescanned" eq "$(n_calls 'omarchy-shell -q shell rescanPlugins')" 1
check "the plugin is enabled under its mac-remote.* id" eq "$(n_calls 'omarchy plugin enable mac-remote.controls')" 1
check "the plugin manifest has the mac-remote.* id" eq "$(jq -r .id "$plugin/manifest.json")" mac-remote.controls
check "menu row is added" has "$row" "$menu"
check "menu marker is added" has "$mark" "$menu"
check "menu row goes right after the opening brace" \
  eq "$(grep -n -A2 '^{' "$menu" | sed -n '1,3p' | sed 's/^[0-9]*[:-]//' | tr '\n' '~')" "{~$mark~$row~"
check "menu keeps the user's own entries and comments" \
  eq "$(grep -vF -e "$mark" -e "$row" "$menu")" "$(cat "$FAKE/menu.orig")"
check "Hyprland is reloaded" eq "$(n_calls 'hyprctl reload')" 1
check "enable leaves macs.json alone" same "$macs" "$FAKE/macs.orig"
check "enable never touches the keyring" lacks "secret-tool" "$FAKE/calls"
check "enable never calls systemctl" lacks "systemctl" "$FAKE/calls"
check "status after enable succeeds" mr status
check "status after enable: loaded in Hyprland" has "hyprland:     yes" "$FAKE/out"
check "status after enable: menu row" has "menu row:     yes" "$FAKE/out"
check "status after enable: plugin copied and enabled" has "shell plugin: copied, enabled" "$FAKE/out"

sleep 0.05
touch "$FAKE/marker"
check "second enable succeeds" enable_ok
check "second enable keeps one menu row" eq "$(grep -cF '"remote"' "$menu")" 1
check "second enable keeps one menu marker" eq "$(grep -cF 'mac-remote: added by' "$menu")" 1
check "second enable rewrites no plugin file" not_newer "$plugin/Controls.qml" "$FAKE/marker"
check "second enable leaves the stub alone" not_newer "$stub" "$FAKE/marker"
check "second enable reloads Hyprland again" eq "$(n_calls 'hyprctl reload')" 2

check "disable succeeds" mr disable
check "disable removes the stub" missing "$stub"
check "disable restores the menu file" same "$menu" "$FAKE/menu.orig"
check "disable disables the plugin" eq "$(n_calls 'omarchy plugin disable mac-remote.controls')" 1
check "disable removes the plugin copy" missing "$plugin"
check "disable rescans plugins" eq "$(n_calls 'omarchy-shell -q shell rescanPlugins')" 3
check "disable reloads Hyprland" eq "$(n_calls 'hyprctl reload')" 3
check "disable keeps macs.json" same "$macs" "$FAKE/macs.orig"
check "disable says the Macs were kept" has "were kept" "$FAKE/out"
check "disable never touches the keyring" lacks "secret-tool" "$FAKE/calls"
check "hyprland.lua is still untouched" same "$hypr" "$FAKE/hypr.orig"
check "a second disable is harmless" mr disable
check "a second disable doesn't try to disable a plugin that is gone" \
  eq "$(n_calls 'omarchy plugin disable mac-remote.controls')" 1
check "status after disable: not loaded" bash -c '"$0" status | grep -q "hyprland:     no"' "$repo/bin/mac-remote"

# The stub, run by Lua: loads the packaged module, and is harmless once the package is gone --
new_sandbox
check "enable for the stub test" enable_ok
echo 'probe_loads = (probe_loads or 0) + 1' >"$share/mac-remote.lua"
check "the stub runs the packaged module once" lua_stub 1
rm "$share/mac-remote.lua"
check "the stub does nothing when the package is removed" lua_stub 0

# No menu file: created with the row, and removed again by disable ------------------------------
new_sandbox
check "enable without a menu file succeeds" enable_ok
check "the menu file is created with the row" eq "$(cat "$menu")" "$(printf '{\n%s\n%s\n}' "$mark" "$row")"
mr disable
check "disable removes the menu file enable created" missing "$menu"
check "disable removes the extensions folder enable created" missing "$(dirname "$menu")"

# Plugin enable needs retries; never works -----------------------------------------------------
new_sandbox
export FAKE_ENABLE_FAILS=3
check "enable with a slow shell succeeds" enable_ok
check "plugin enable is retried until it works" eq "$(n_calls 'omarchy plugin enable mac-remote.controls')" 4
new_sandbox
export FAKE_ENABLE_FAILS=99
check "enable exits 1 when the plugin won't enable" fails mr enable
mr enable
check "plugin enable is tried 10 times" eq "$(n_calls 'omarchy plugin enable mac-remote.controls')" 20
check "the warning says to run enable again" has "run 'mac-remote enable' again" "$FAKE/out"
check "the rest of enable still happened" exists "$stub"
check "the menu row was still added" has "$row" "$menu"
check "Hyprland was still reloaded" eq "$(n_calls 'hyprctl reload')" 2
export FAKE_SHELL=down
check "status works without the Omarchy shell" mr status
check "status says the plugin state is unknown" has "shell plugin: copied, unknown" "$FAKE/out"
unset FAKE_ENABLE_FAILS FAKE_SHELL

# A package upgrade: changed plugin files are copied, dropped ones removed ----------------------
new_sandbox
check "enable before the upgrade" enable_ok
echo '// new' >>"$share/plugin/Pill.qml"
echo 'import QtQuick' >"$share/plugin/New.qml"
rm "$share/plugin/Controls.qml"
check "enable after the upgrade" enable_ok
check "a changed plugin file is updated" same "$share/plugin/Pill.qml" "$plugin/Pill.qml"
check "a new plugin file is copied" exists "$plugin/New.qml"
check "a plugin file the package dropped is removed" missing "$plugin/Controls.qml"

# The package isn't installed: enable refuses and writes nothing ----------------------------------
new_sandbox
rm -rf "$share"
check "enable without the package fails" fails mr enable
mr enable
check "the failure says to reinstall" has "reinstall mac-remote" "$FAKE/out"
check "nothing was written into the home" eq "$(find "$HOME" -type f | wc -l | tr -d ' ')" 1
check "status says the package is missing" bash -c '"$0" status | grep -q "package:      no"' "$repo/bin/mac-remote"

# A menu file that already has a "remote" key is left alone, also by disable --------------------
new_sandbox
mkdir -p "$(dirname "$menu")"
printf '{\n  "remote": {"label": "Mine", "action": "true"},\n}\n' >"$menu"
cp "$menu" "$FAKE/menu.orig"
check "enable with an existing remote row succeeds" enable_ok
check "an existing remote row is not touched" same "$menu" "$FAKE/menu.orig"
mr disable
check "disable leaves the user's own remote row" same "$menu" "$FAKE/menu.orig"

# A "remote" that isn't the key (a comment, a value) doesn't stop the row being added ----------
new_sandbox
mkdir -p "$(dirname "$menu")"
printf '{\n  // see "remote" below\n  "x": {"label": "remote", "action": "true"},\n}\n' >"$menu"
check "enable with \"remote\" only in a comment and a value" enable_ok
check "the Remote row is still added" has "$row" "$menu"

# The opening brace may share its line with the first entry ------------------------------------
new_sandbox
mkdir -p "$(dirname "$menu")"
printf '{"a": {"label": "A", "action": "true"}}\n' >"$menu"
check "enable on a one-line menu succeeds" enable_ok
check "a one-line menu keeps its entry after the row" \
  eq "$(grep -vF -e "$mark" -e "$row" "$menu" | tr '\n' '~')" '{~"a": {"label": "A", "action": "true"}}~'
mr disable
check "disable restores the line split in two" eq "$(tr -d '\n' <"$menu")" '{"a": {"label": "A", "action": "true"}}'

# A menu file without any brace gets a warning, not a broken file --------------------------------
new_sandbox
mkdir -p "$(dirname "$menu")"
echo '// only a comment' >"$menu"
check "enable on a menu without a brace succeeds" enable_ok
check "a menu without a brace is left as it was" eq "$(cat "$menu")" '// only a comment'
check "a menu without a brace is reported" has "no opening" "$FAKE/out"

# A row written by an older install (another marker, another icon) is removed by disable --------
new_sandbox
mkdir -p "$(dirname "$menu")"
printf '{\n  // mac-remote: added by install.sh\n  "remote": {"icon":"x","label":"Remote","action":"mac-connect pick"},\n  "a": 1,\n}\n' >"$menu"
mr disable
check "disable removes an older install's marker and row" eq "$(cat "$menu")" "$(printf '{\n  "a": 1,\n}')"

# A menu file disable can't write is left exactly as it was ---------------------------------------
new_sandbox
check "enable for the read-only disable" enable_ok
cp "$menu" "$FAKE/menu.enabled"
chmod a-w "$(dirname "$menu")" "$menu"
check "disable with a read-only menu file fails" fails mr disable
mr disable
chmod u+w "$(dirname "$menu")" "$menu"
check "read-only disable: menu file unchanged" same "$menu" "$FAKE/menu.enabled"
check "read-only disable: says what to remove" has "Remove its two mac-remote lines yourself" "$FAKE/out"
check "read-only disable: the stub is still removed" missing "$stub"
check "read-only disable: no temp files left" \
  eq "$(find "$HOME/.config" -type f -name '*.??????' | wc -l | tr -d ' ')" 0

# A menu file that is a symlink (dotfiles) stays a symlink ---------------------------------------
new_sandbox
mkdir -p "$(dirname "$menu")" "$HOME/dotfiles"
printf '{\n  "a": 1,\n}\n' >"$HOME/dotfiles/menu.jsonc"
ln -s "$HOME/dotfiles/menu.jsonc" "$menu"
check "enable with a symlinked menu file" enable_ok
check "the menu file is still a symlink after enable" test -L "$menu"
check "the row went into the link's target" has "$row" "$HOME/dotfiles/menu.jsonc"
mr disable
check "the menu file is still a symlink after disable" test -L "$menu"
check "disable restores the link's target" eq "$(cat "$HOME/dotfiles/menu.jsonc")" "$(printf '{\n  "a": 1,\n}')"

# XDG dirs are honoured -------------------------------------------------------------------------
new_sandbox
export XDG_CONFIG_HOME=$FAKE/xdg-config XDG_STATE_HOME=$FAKE/xdg-state
check "enable with XDG dirs set" enable_ok
check "the stub goes under XDG_STATE_HOME" exists "$XDG_STATE_HOME/omarchy/toggles/hypr/mac-remote.lua"
check "the plugin goes under XDG_CONFIG_HOME" exists "$XDG_CONFIG_HOME/omarchy/plugins/mac-remote.controls/manifest.json"
check "the menu row goes under XDG_CONFIG_HOME" has "$row" "$XDG_CONFIG_HOME/omarchy/extensions/omarchy-menu.jsonc"
mr disable
check "disable with XDG dirs removes the stub" missing "$XDG_STATE_HOME/omarchy/toggles/hypr/mac-remote.lua"
unset XDG_CONFIG_HOME XDG_STATE_HOME

# An earlier hand install is pointed out --------------------------------------------------------
new_sandbox
echo 'require("hypr.mac-remote")' >>"$hypr"
touch "$HOME/.config/hypr/mac-remote.lua"
mkdir -p "$HOME/.local/bin" "$HOME/.config/omarchy/plugins/someone.mac-remote"
touch "$HOME/.local/bin/mac-connect"
check "enable with a hand install still succeeds" enable_ok
check "the hand-installed module is named" has "$HOME/.config/hypr/mac-remote.lua" "$FAKE/out"
check "the require line is named" has 'require("hypr.mac-remote") line' "$FAKE/out"
check "the hand-installed mac-connect is named" has "$HOME/.local/bin/mac-connect" "$FAKE/out"
check "the hand-installed plugin is named" has "plugins/someone.mac-remote" "$FAKE/out"
new_sandbox
check "a clean enable has no hand-install warning" enable_ok
check "a clean enable says nothing about an earlier install" lacks "hand-installed" "$FAKE/out"

# Reloading: a stale Hyprland signature falls back; Hyprland down warns ---------------------------
new_sandbox
export FAKE_HYPRCTL=stale
check "enable with a stale Hyprland signature succeeds" enable_ok
check "the reload falls back to the running instance" eq "$(n_calls 'hyprctl --instance 0 reload')" 1
check "no reload warning when the fallback works" lacks "could not reload" "$FAKE/out"
new_sandbox
export FAKE_HYPRCTL=down
check "enable without a reachable Hyprland succeeds" enable_ok
check "enable warns that Hyprland wasn't reloaded" has "could not reload Hyprland" "$FAKE/out"
check "disable without a reachable Hyprland succeeds" mr disable
check "disable warns that Hyprland wasn't reloaded" has "could not reload Hyprland" "$FAKE/out"
unset FAKE_HYPRCTL

# Usage ---------------------------------------------------------------------------------------
new_sandbox
check "no command is a usage error" eq "$("$repo/bin/mac-remote" 2>/dev/null; echo $?)" 2
check "an unknown command is a usage error" eq "$("$repo/bin/mac-remote" bogus 2>/dev/null; echo $?)" 2
check "--help prints the commands" bash -c '"$0" --help | grep -q "mac-remote disable"' "$repo/bin/mac-remote"

finish
