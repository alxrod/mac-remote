#!/usr/bin/env bash
# Tests for mac-connect, sealed (see lib.sh): fake Omarchy commands, keyring, tailscale and
# openssc, config and state in a scratch HOME. Nothing touches the real desktop or keyring.
set -uo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
mac_connect=$repo/bin/mac-connect

# new_sandbox: a fresh seal with config and state dirs, and mac-connect pointed at the fake openssc.
new_sandbox() {
  seal
  export XDG_CONFIG_HOME=$HOME/.config XDG_STATE_HOME=$HOME/.local/state
  export MAC_REMOTE_OPENSSC=$fakes/openssc
  unset PICK INPUT MODE
  list=$XDG_CONFIG_HOME/mac-remote/macs.json
  state=$XDG_STATE_HOME/mac-remote
  mkdir -p "${list%/*}" "$state"
}
no_temp_files() { [[ -z $(find "$TMPDIR" "${list%/*}" -name '*.??????' 2>/dev/null) ]]; }
write_list() { printf '%s' "$1" >"$list"; }
mc() { "$mac_connect" "$@"; }
list_is() { jq -e "$1" "$list" >/dev/null; } # list_is JQ-EXPRESSION
secret() { secret-tool lookup service mac-remote host "$1"; }

studio='{"name":"Studio","host":"100.64.0.10","user":"alice"}'
air='{"name":"Air","host":"100.64.0.11","user":"carol","scale":0.75}'

# --- Bad lists: notify, name the problem, exit 1, launch nothing ---------------------------------
bad_list() { # description, file content, text the notification must contain
  new_sandbox
  write_list "$2"
  PICK=anything mc pick 2>/dev/null
  local rc=$?
  check "$1: exits 1" test "$rc" -eq 1
  check "$1: notification names the problem" has "$3" "$FAKE/notify"
  check "$1: nothing launched" no_file "$FAKE/openssc.argv"
}
bad_list "not a list" '{"name":"a"}' "is not a list"
bad_list "not json" 'not json' "parse error"
bad_list "two lists in one file" '[] []' "must hold one list"
bad_list "empty name" '[{"name":"","host":"h","user":"u"}]' "needs name, host and user"
bad_list "scale that is not a number" '[{"name":"a","host":"h","user":"u","scale":"big"}]' "scale must be a number"
bad_list "host with an @" '[{"name":"a","host":"u@h","user":"u"}]' "host u@h has a space or @"
bad_list "entry without user" '[{"name":"a","host":"h"}]' "needs name, host and user"
bad_list "entry that is not an object" '[7]' "needs name, host and user"
bad_list "duplicate host" '[{"name":"a","host":"h","user":"u"},{"name":"b","host":"h","user":"u"}]' "host h is listed twice"

new_sandbox
mc connect 100.64.0.12 2>"$FAKE/stderr"
check "errors are also printed for terminal use" has "mac-connect: No saved Mac at 100.64.0.12" "$FAKE/stderr"

new_sandbox
: >"$list"
PICK_Remote="Add Mac" PICK_Add_Mac=manually INPUT=10.0.0.5 mc pick
check "empty file counts as an empty list: add works" list_is '. == [{name:"10.0.0.5",host:"10.0.0.5",user:"alice"}]'

for typed in '@10.0.0.5' 'bob@' '@'; do
  new_sandbox
  write_list "[$studio]"
  PICK_Remote="Add Mac" PICK_Add_Mac=manually INPUT=$typed mc pick 2>/dev/null
  check "add manual '$typed': refused" test "$?" -eq 1
  check "add manual '$typed': list unchanged" list_is '. == ['"$studio"']'
  check "add manual '$typed': no temp files left" no_temp_files
  PICK=anything mc pick
  check "add manual '$typed': the menu still opens" test "$?" -eq 0
done

new_sandbox
printf '\n  \n' >"$list"
PICK=anything mc pick
check "whitespace-only file counts as an empty list" test "$?" -eq 0

new_sandbox
PICK_Remote="Add Mac" PICK_Add_Mac=manually INPUT=' bob@10.0.0.6 ' mc pick
check "add manual user@host: splits user and host, trims spaces" list_is '. == [{name:"10.0.0.6",host:"10.0.0.6",user:"bob"}]'

new_sandbox
PICK=anything mc pick
check "missing list is empty, not an error" test "$?" -eq 0
check "missing list still shows Add and Remove" has "Add Mac…" "$FAKE/menu.Remote"

# --- pick -----------------------------------------------------------------------------------------
new_sandbox
write_list "[$studio,$air]"
echo 100.64.0.11 >"$state/last"
PICK=nothing-matches mc pick
check "cancel exits 0" test "$?" -eq 0
check "cancel launches nothing" no_file "$FAKE/openssc.argv"
check "cancel opens no terminal" no_file "$FAKE/terminal"
expected=$'\tAir\tcarol@100.64.0.11\n\tStudio\talice@100.64.0.10\n＋\tAdd Mac…\n−\tRemove Mac…'
check "rows: last-used first, then file order, then Add and Remove" test "$(<"$FAKE/menu.Remote")" == "$expected"

new_sandbox
write_list "[$studio,$air]"
mc pick </dev/null
expected=$'\tStudio\talice@100.64.0.10\n\tAir\tcarol@100.64.0.11\n＋\tAdd Mac…\n−\tRemove Mac…'
check "rows: file order without a last-used host" test "$(<"$FAKE/menu.Remote")" == "$expected"

new_sandbox
write_list "[$studio,$air]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.11
PICK=Air mc pick
check "picking a Mac connects to the host after the @" has "--host 100.64.0.11 --user carol --scale 0.75" "$FAKE/openssc.argv"

# --- connect ----------------------------------------------------------------------------------------
new_sandbox
write_list "[$studio]"
mc connect 100.64.0.10
check "no password: exits 0" test "$?" -eq 0
check "no password: terminal gets the chained command" \
  test "$(<"$FAKE/terminal")" == "mac-connect ask 100.64.0.10 && setsid -f mac-connect connect 100.64.0.10 </dev/null >/dev/null 2>&1"
check "no password: openssc not run" no_file "$FAKE/openssc.argv"
check "no password: last not recorded" no_file "$state/last"

new_sandbox
write_list "[$studio]"
printf '' | secret-tool store --label=x service mac-remote host 100.64.0.10
mc connect 100.64.0.10
check "empty password counts as missing" has "mac-connect ask 100.64.0.10" "$FAKE/terminal"

new_sandbox
write_list '[{"name":"Odd","host":"a;b","user":"u"}]'
mc connect "a;b"
check "terminal command quotes awkward hosts" has "mac-connect ask a\\;b && " "$FAKE/terminal"

new_sandbox
write_list "[$studio]"
mc connect 100.64.0.12 2>/dev/null
check "unknown host: exits 1" test "$?" -eq 1
check "unknown host: says so" has "No saved Mac at 100.64.0.12" "$FAKE/notify"

new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
mc connect 100.64.0.10
check "success: exits 0" test "$?" -eq 0
check "success: openssc arguments, scale defaults to 0.5" \
  test "$(<"$FAKE/openssc.argv")" == "--host 100.64.0.10 --user alice --scale 0.5"
check "success: password reaches openssc through SS_PASSWORD" test "$(<"$FAKE/openssc.env")" == "s3cret-pw"
check "success: password not in openssc's argv" lacks "s3cret-pw" "$FAKE/openssc.argv"
check "success: last-used host recorded" test "$(<"$state/last")" == "100.64.0.10"
check "success: stderr appended to openssc.log" has "connected:" "$state/openssc.log"
check "success: password not in openssc.log" lacks "s3cret-pw" "$state/openssc.log"
check "success: says it is connecting, by name" \
  test "$(<"$FAKE/notify")" == $'--transient\tMac remote\tConnecting to Studio…'
check "success: the Mac was probed on the Screen Sharing port first" has "100.64.0.10 5900" "$FAKE/probes"
mc connect 100.64.0.10
check "log accumulates across sessions" test "$(grep -c '^connected:' "$state/openssc.log")" -eq 2

new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
MODE=auth mc connect 100.64.0.10
check "auth failure: exits 1" test "$?" -eq 1
check "auth failure: says the password was wrong, by name" has $'Mac remote\tWrong password for Studio' "$FAKE/notify"
check "auth failure: offers password re-entry" \
  has $'--action\tRe-enter password\tomarchy-launch-floating-terminal-with-presentation\tmac-connect ask 100.64.0.10 && setsid -f mac-connect connect 100.64.0.10 </dev/null >/dev/null 2>&1' "$FAKE/notify"
check "auth failure: password not in openssc.log" lacks "s3cret-pw" "$state/openssc.log"
check "auth failure: password not passed to the notifier" test -z "$(cat "$FAKE/notify.env" 2>/dev/null)"
check "auth failure: no temp files left" no_temp_files
check "log is private (0600)" test -n "$(find "$state/openssc.log" -perm 0600)"
MODE=ok mc connect 100.64.0.10
: >"$FAKE/notify"
MODE=auth mc connect 100.64.0.10
check "re-entry is judged per session, not from older log lines" has "Re-enter password" "$FAKE/notify"

new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
MODE=drop mc connect 100.64.0.10
check "drop after connected: exits 1" test "$?" -eq 1
check "drop after connected: names the Mac and the reason" has "Session with Studio ended: error: connection reset" "$FAKE/notify"
check "drop after connected: no re-entry action" lacks "Re-enter" "$FAKE/notify"

for answer in 'Error: short proof' 'Error: empty proof' 'Error: server M2 verification failed' \
  'Error: authentication failed: SecurityResult=1'; do
  new_sandbox
  write_list "[$studio]"
  printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
  FAKE_STDERR="connecting to 100.64.0.10:5900 as alice...\n$answer\n" MODE=fail mc connect 100.64.0.10
  check "'$answer' counts as a wrong password" has "Wrong password for Studio" "$FAKE/notify"
  check "'$answer' offers password re-entry" has "Re-enter password" "$FAKE/notify"
done

# Other failures before connecting: openssc's whole error on one line, and no password re-entry,
# since the password isn't the problem.
new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
FAKE_STDERR='connecting to 100.64.0.10:5900 as alice...\nError: connect to 100.64.0.10:5900\n\nCaused by:\n    Connection refused (os error 111)\n' \
  MODE=fail mc connect 100.64.0.10
check "other failure: exits 1" test "$?" -eq 1
check "other failure: names the Mac and gives the whole error" \
  has $'Mac remote\tCould not connect to Studio: connect to 100.64.0.10:5900: Connection refused (os error 111)' "$FAKE/notify"
check "other failure: no re-entry action" lacks "Re-enter" "$FAKE/notify"

# Unreachable Mac: fail fast with its name, before asking for a password or starting openssc ---
new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
touch "$FAKE/unreachable"
mc connect 100.64.0.10 2>/dev/null
check "unreachable: exits 1" test "$?" -eq 1
check "unreachable: says which Mac can't be reached" has "Can't reach Studio (100.64.0.10)" "$FAKE/notify"
check "unreachable: openssc not started" no_file "$FAKE/openssc.argv"
check "unreachable: no re-entry action" lacks "Re-enter" "$FAKE/notify"
check "unreachable: last-used host not changed" no_file "$state/last"

new_sandbox
write_list "[$studio]"
touch "$FAKE/unreachable"
mc connect 100.64.0.10 2>/dev/null
check "unreachable without a password: no password terminal" no_file "$FAKE/terminal"
check "unreachable without a password: says which Mac can't be reached" has "Can't reach Studio" "$FAKE/notify"

# --- ask --------------------------------------------------------------------------------------------
new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | mc ask 100.64.0.10
check "ask stores the password under the host" test "$(secret 100.64.0.10)" == "s3cret-pw"
check "ask labels it with the Mac's name" has "Mac remote: Studio" "$FAKE/secret.labels"

# --- add --------------------------------------------------------------------------------------------
new_sandbox
PICK_Remote="Add Mac" PICK_Add_Mac=zzz-nothing mc pick
expected=$'\tmy-mac\t100.64.0.10\n\told-mac\t100.64.0.12 (offline)\n\tEnter address manually…'
check "add rows: macOS peers only, first IP, offline marked, manual last" test "$(<"$FAKE/menu.Add Mac")" == "$expected"
check "add cancel: saves nothing" no_file "$list"

new_sandbox
PICK_Remote="Add Mac" PICK_Add_Mac=my-mac mc pick
check "add tailscale Mac: saved with HostName and \$USER" \
  list_is '. == [{name:"my-mac",host:"100.64.0.10",user:"alice"}]'
check "add tailscale Mac: goes on to connect, which asks for the password" \
  has "mac-connect ask 100.64.0.10 && setsid -f mac-connect connect 100.64.0.10 </dev/null >/dev/null 2>&1" "$FAKE/terminal"

new_sandbox
PICK_Remote="Add Mac" PICK_Add_Mac=old-mac mc pick
check "add offline Mac: host has no ' (offline)' suffix" list_is '.[0].host == "100.64.0.12"'

new_sandbox
PICK_Remote="Add Mac" PICK_Add_Mac=manually INPUT=10.0.0.5 mc pick
check "add manual: asks for the address" test "$(<"$FAKE/input.prompt")" == "Mac address"
check "add manual: name is the address" list_is '. == [{name:"10.0.0.5",host:"10.0.0.5",user:"alice"}]'
check "add manual: goes on to connect" has "mac-connect ask 10.0.0.5" "$FAKE/terminal"

new_sandbox
PICK_Remote="Add Mac" PICK_Add_Mac=manually mc pick
check "add manual cancelled: saves nothing" no_file "$list"

new_sandbox
write_list '[{"name":"Mine","host":"100.64.0.10","user":"carol","scale":2}]'
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
PICK_Remote="Add Mac" PICK_Add_Mac=my-mac mc pick
check "add duplicate host: keeps the existing entry" \
  list_is '. == [{name:"Mine",host:"100.64.0.10",user:"carol",scale:2}]'
check "add duplicate host: connects with the existing entry" \
  test "$(<"$FAKE/openssc.argv")" == "--host 100.64.0.10 --user carol --scale 2"

# --- remove -----------------------------------------------------------------------------------------
new_sandbox
write_list "[$studio,$air]"
printf 'pw1' | secret-tool store --label=x service mac-remote host 100.64.0.10
printf 'pw2' | secret-tool store --label=x service mac-remote host 100.64.0.11
PICK_Remote="Remove Mac" PICK_Remove_Mac=Studio mc pick
check "remove rows: Macs only" test "$(<"$FAKE/menu.Remove Mac")" == $'\tStudio\talice@100.64.0.10\n\tAir\tcarol@100.64.0.11'
check "remove deletes the entry, keeps the others" list_is '. == ['"$air"']'
check "remove clears that Mac's secret" test -z "$(secret 100.64.0.10)"
check "remove keeps the other secret" test "$(secret 100.64.0.11)" == "pw2"
check "remove notifies with the Mac's name" has "Removed Studio" "$FAKE/notify"
check "remove leaves no temp files behind" test "$(find "${list%/*}" -type f | wc -l)" -eq 1

new_sandbox
write_list "[$studio]"
PICK_Remote="Remove Mac" PICK_Remove_Mac=zzz-nothing mc pick
check "remove cancelled: list unchanged" list_is '. == ['"$studio"']'

mini='{"name":"Mini","host":"100.64.0.14","user":"alice"}'
new_sandbox
write_list "[$studio,$air,$mini]"
echo 100.64.0.14 >"$state/last"
PICK_Remote="Remove Mac" PICK_Remove_Mac=Air mc pick
check "remove keeps file order when a Mac was last used" list_is '. == ['"$studio,$mini"']'

new_sandbox
write_list "[$studio,$air]"
echo 100.64.0.11 >"$state/last"
PICK_Remote="Add Mac" PICK_Add_Mac=old-mac mc pick
check "add appends after the existing order when a Mac was last used" \
  list_is 'map(.host) == ["100.64.0.10","100.64.0.11","100.64.0.12"]'

new_sandbox
mc bogus 2>/dev/null
check "unknown command exits 2" test "$?" -eq 2

new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
seq 1 4100 | sed 's/^/old line /' >"$state/openssc.log"
MODE=ok mc connect 100.64.0.10
check "log is trimmed once it passes 4000 lines" test "$(wc -l <"$state/openssc.log" | tr -d ' ')" -le 2000
check "trimming keeps the newest session" has "connected:" "$state/openssc.log"

# --- openssc missing: say so, by path, before anything else ------------------------------------
new_sandbox
write_list "[$studio]"
printf 's3cret-pw' | secret-tool store --label=x service mac-remote host 100.64.0.10
MAC_REMOTE_OPENSSC=$FAKE/nowhere/openssc mc connect 100.64.0.10 2>/dev/null
check "openssc missing: exits 1" test "$?" -eq 1
check "openssc missing: names where it should be" has "openssc is not installed at $FAKE/nowhere/openssc" "$FAKE/notify"
check "openssc missing: no password terminal" no_file "$FAKE/terminal"

finish
