#!/usr/bin/env bash
# Tests for the AUR recipe, sealed (see lib.sh) and without building anything: the PKGBUILD's
# package() runs against this checkout and a stand-in for the built openssc, then the packaged
# mac-remote is enabled into a scratch HOME. .SRCINFO is compared with makepkg --printsrcinfo,
# which only reads the PKGBUILD (skipped where makepkg isn't installed).
# Single-quoted $... below is meant for the inner shell or for grep, not this one.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
aur=$repo/packaging/aur/mac-remote

# Read the recipe's variables in a subshell.
# shellcheck source=/dev/null
pkgvar() { (cd "$aur" && source ./PKGBUILD && eval "printf '%s\n' \"\${$1[@]}\""); }
commit=$(pkgvar _openssc_commit)
pkgver=$(pkgvar pkgver)

check "the PKGBUILD parses" bash -n "$aur/PKGBUILD"
check "the .install file parses" bash -n "$aur/mac-remote.install"
check "openssc is pinned to a full commit hash" eq "$([[ $commit =~ ^[0-9a-f]{40}$ ]] && echo y)" y
check "the openssc source is that commit's archive" \
  has "https://github.com/tai/openssc/archive/$commit.tar.gz" <(pkgvar source)
check "the openssc archive has a real checksum" eq "$(pkgvar sha256sums | sed -n 2p | grep -cE '^[0-9a-f]{64}$')" 1
check "the mac-remote source is the v\$pkgver tag" \
  has "https://github.com/alxrod/mac-remote/archive/v$pkgver.tar.gz" <(pkgvar source)
check "the untagged source's SKIP is marked TODO" grep -q 'TODO: v0.1.0' "$aur/PKGBUILD"
check "x86_64 and aarch64" eq "$(pkgvar arch | tr '\n' ' ')" "x86_64 aarch64 "
check "the patch to apply is in the repo" exists "$repo/openssc/0001-Tag-the-window-with-the-Mac-screen-shape.patch"
check "openssc's own license is kept" grep -q 'Copyright (c) 2026 Taisuke Yamada' "$repo/openssc/LICENSE"
if command -v makepkg >/dev/null 2>&1 || PATH=$REAL_PATH command -v makepkg >/dev/null 2>&1; then
  check ".SRCINFO matches makepkg --printsrcinfo" \
    eq "$(cd "$aur" && PATH=$REAL_PATH makepkg --printsrcinfo)" "$(cat "$aur/.SRCINFO")"
else
  echo "skip: makepkg is not installed, .SRCINFO not compared"
fi

# package() into a scratch pkgdir -------------------------------------------------------------
seal
srcdir=$FAKE/src
pkgdir=$FAKE/pkg
mkdir -p "$srcdir/mac-remote-$pkgver" "$srcdir/openssc-$commit/target/release" "$pkgdir"
(cd "$repo" && git ls-files -z | xargs -0 cp --parents -t "$srcdir/mac-remote-$pkgver")
cp "$fakes/openssc" "$srcdir/openssc-$commit/target/release/openssc"
cp "$repo/openssc/LICENSE" "$srcdir/openssc-$commit/LICENSE"
check "package() runs" env srcdir="$srcdir" pkgdir="$pkgdir" \
  bash -c 'set -e; cd "$srcdir" && source "$1" && package' _ "$aur/PKGBUILD"

# Every file the package installs, and nothing else.
expected='/usr/bin/mac-connect
/usr/bin/mac-remote
/usr/lib/mac-remote/openssc
/usr/share/doc/mac-remote/README.md
/usr/share/licenses/mac-remote/LICENSE
/usr/share/licenses/mac-remote/openssc-LICENSE
/usr/share/mac-remote/mac-remote.lua
/usr/share/mac-remote/plugin/Controls.qml
/usr/share/mac-remote/plugin/Pill.qml
/usr/share/mac-remote/plugin/manifest.json'
check "the package holds exactly the expected files" eq "$(cd "$pkgdir" && find . -type f | sed 's/^\.//' | LC_ALL=C sort)" "$expected"
for f in usr/bin/mac-remote usr/bin/mac-connect usr/lib/mac-remote/openssc; do
  check "$f is executable" test -x "$pkgdir/$f"
done
check "the module is not executable" test ! -x "$pkgdir/usr/share/mac-remote/mac-remote.lua"
check "mac-remote looks for its files where the package puts them" \
  grep -q 'SHARE=${MAC_REMOTE_SHARE:-/usr/share/mac-remote}' "$pkgdir/usr/bin/mac-remote"
check "mac-connect looks for openssc where the package puts it" \
  grep -q 'openssc=${MAC_REMOTE_OPENSSC:-/usr/lib/mac-remote/openssc}' "$pkgdir/usr/bin/mac-connect"
check "no Mac list in the package" eq "$(find "$pkgdir" -name 'macs*' | wc -l | tr -d ' ')" 0

# The packaged files, enabled for a user ------------------------------------------------------
export MAC_REMOTE_SHARE=$pkgdir/usr/share/mac-remote MAC_REMOTE_OPENSSC=$pkgdir/usr/lib/mac-remote/openssc
stub=$HOME/.local/state/omarchy/toggles/hypr/mac-remote.lua
quiet() { "$@" >/dev/null 2>&1; }
check "the packaged mac-remote enables" quiet "$pkgdir/usr/bin/mac-remote" enable
check "the stub points at the packaged module" has "[==[$pkgdir/usr/share/mac-remote/mac-remote.lua]==]" "$stub"
check "the packaged plugin is copied in" \
  same "$pkgdir/usr/share/mac-remote/plugin/manifest.json" "$HOME/.config/omarchy/plugins/mac-remote.controls/manifest.json"
check "status reports the package as installed" \
  bash -c '"$0" status | grep -q "package:      yes"' "$pkgdir/usr/bin/mac-remote"
check "the packaged mac-remote disables" quiet "$pkgdir/usr/bin/mac-remote" disable
check "nothing of mac-remote is left in the home" \
  eq "$(find "$HOME" -mindepth 1 -name '*mac-remote*' | wc -l | tr -d ' ')" 0

finish
