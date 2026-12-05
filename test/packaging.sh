#!/usr/bin/env bash
# Tests for the package recipe, sealed (see lib.sh) and without building anything: the PKGBUILD's
# package() runs against this checkout (as the release builds do) and against an unpacked tarball
# (as the AUR recipe does), with a stand-in for the built openssc; then the packaged mac-remote is
# enabled into a scratch HOME. packaging/aur/release.sh writes the AUR recipe from a stand-in
# tarball, and its .SRCINFO is compared with makepkg --printsrcinfo, which only reads the PKGBUILD
# (skipped where makepkg isn't installed).
# Single-quoted $... below is meant for the inner shell or for grep, not this one.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
recipe=$repo/packaging

# Read a recipe's variables in a subshell.
# shellcheck source=/dev/null
pkgvar() { (cd "${2:-$recipe}" && source ./PKGBUILD && eval "printf '%s\n' \"\${$1[@]}\""); }
commit=$(pkgvar _openssc_commit)
pkgver=$(pkgvar pkgver)
openssc_url="https://github.com/tai/openssc/archive/$commit.tar.gz"
openssc_sum=$(pkgvar sha256sums)

check "the PKGBUILD parses" bash -n "$recipe/PKGBUILD"
check "the .install file parses" bash -n "$recipe/mac-remote.install"
check "openssc is pinned to a full commit hash" eq "$([[ $commit =~ ^[0-9a-f]{40}$ ]] && echo y)" y
check "the checkout builds itself: openssc is the only download" eq "$(pkgvar source)" "openssc-$commit.tar.gz::$openssc_url"
check "the openssc archive has a real checksum" eq "$(grep -cE '^[0-9a-f]{64}$' <<<"$openssc_sum")" 1
check "no SKIP checksums" lacks "SKIP" "$recipe/PKGBUILD"
check "x86_64 and aarch64" eq "$(pkgvar arch | tr '\n' ' ')" "x86_64 aarch64 "
check "no -debug package (build paths are remapped instead)" has "'!debug'" "$recipe/PKGBUILD"
check "the patches to apply are in the repo" exists "$repo/openssc/0001-Tag-the-window-with-the-Mac-screen-shape.patch"
check "the edge-tile fix is in the repo" exists "$repo/openssc/0002-Clip-MVS-tiles-that-overhang-the-framebuffer-edge.patch"
check "openssc's own license is kept" grep -q 'Copyright (c) 2026 Taisuke Yamada' "$repo/openssc/LICENSE"

# The AUR recipe, from a stand-in for the v$pkgver tarball --------------------------------------
seal
if PATH=$REAL_PATH command -v makepkg >/dev/null 2>&1; then
  aur=$FAKE/aur
  echo "a stand-in for the tag's tarball" >"$FAKE/tag.tar.gz"
  tag_sum=$(sha256sum "$FAKE/tag.tar.gz" | cut -d' ' -f1)
  check "release.sh writes the AUR recipe" env PATH="$REAL_PATH" AUR_OUT="$aur" RELEASE_TARBALL="$FAKE/tag.tar.gz" \
    bash -c '"$0" >/dev/null' "$recipe/aur/release.sh"
  check "its sources: the v\$pkgver tag's tarball, then openssc" eq "$(pkgvar source "$aur" | tr '\n' ' ')" \
    "mac-remote-$pkgver.tar.gz::https://github.com/alxrod/mac-remote/archive/v$pkgver.tar.gz openssc-$commit.tar.gz::$openssc_url "
  check "its checksums: the tarball's, then openssc's" eq "$(pkgvar sha256sums "$aur" | tr '\n' ' ')" "$tag_sum $openssc_sum "
  check "only the source and sha256sums lines differ from packaging/PKGBUILD" \
    eq "$(diff "$recipe/PKGBUILD" "$aur/PKGBUILD" | grep '^[<>]' | cut -c1-14 | tr '\n' ' ')" \
    "< source=(\"ope < sha256sums=( > source=(\"\$pk >   \"openssc-\$ > sha256sums=( >   'e74e895fb "
  check "the .install file is copied" same "$recipe/mac-remote.install" "$aur/mac-remote.install"
  check "its .SRCINFO matches makepkg --printsrcinfo" \
    eq "$(cd "$aur" && PATH=$REAL_PATH makepkg --printsrcinfo)" "$(cat "$aur/.SRCINFO")"
  check ".SRCINFO has the tag's tarball" has "source = mac-remote-$pkgver.tar.gz::" "$aur/.SRCINFO"
else
  echo "skip: makepkg is not installed, the AUR recipe isn't written"
fi

# package() into scratch pkgdirs: the checkout, and an unpacked tarball ------------------------
srcdir=$FAKE/src
mkdir -p "$srcdir/openssc-$commit/target/release"
cp "$fakes/openssc" "$srcdir/openssc-$commit/target/release/openssc"
cp "$repo/openssc/LICENSE" "$srcdir/openssc-$commit/LICENSE"
run_package() { # PKGDIR: the PKGBUILD's package(), as makepkg runs it from packaging/
  mkdir -p "$1"
  env srcdir="$srcdir" pkgdir="$1" startdir="$recipe" \
    bash -c 'set -e; cd "$srcdir" && source "$1" && package' _ "$recipe/PKGBUILD"
}
file_list() { (cd "$1" && find . -type f | sed 's/^\.//' | LC_ALL=C sort); }
check "package() runs from the checkout" run_package "$FAKE/pkg-checkout"
check "it took mac-remote's files from the checkout" same "$repo/bin/mac-remote" "$FAKE/pkg-checkout/usr/bin/mac-remote"
mkdir -p "$srcdir/mac-remote-$pkgver"
(cd "$repo" && git ls-files -z | xargs -0 cp --parents -t "$srcdir/mac-remote-$pkgver")
echo "# from the tarball" >>"$srcdir/mac-remote-$pkgver/bin/mac-remote"
pkgdir=$FAKE/pkg
check "package() runs from an unpacked tarball (the AUR recipe)" run_package "$pkgdir"
check "it took mac-remote's files from the tarball, not the checkout" has "# from the tarball" "$pkgdir/usr/bin/mac-remote"
check "both hold the same files" eq "$(file_list "$FAKE/pkg-checkout")" "$(file_list "$pkgdir")"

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
check "the package holds exactly the expected files" eq "$(file_list "$pkgdir")" "$expected"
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
