#!/usr/bin/env bash
# Write the AUR recipe for mac-remote from packaging/PKGBUILD, for the release tag v<pkgver>: the
# same PKGBUILD with the tag's GitHub tarball as an extra source (its sha256 filled in), plus
# mac-remote.install and .SRCINFO, in packaging/aur/mac-remote (or AUR_OUT). Run it after pushing
# the tag, then copy the folder to ssh://aur@aur.archlinux.org/mac-remote.git.
#
#   packaging/aur/release.sh
#
# To try it before tagging, give it a stand-in for the tarball:
#   git archive --prefix=mac-remote-0.1.0/ -o /tmp/m.tar.gz HEAD &&
#     RELEASE_TARBALL=/tmp/m.tar.gz packaging/aur/release.sh
set -euo pipefail
command -v makepkg >/dev/null || { echo "release.sh: needs makepkg (run it on Arch/Omarchy)" >&2; exit 1; }
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
src=$here/..
out=${AUR_OUT:-$here/mac-remote}
pkgver=$(sed -n 's/^pkgver=//p' "$src/PKGBUILD")
url=$(sed -n 's/^url="\(.*\)"$/\1/p' "$src/PKGBUILD")
[[ -n $pkgver && -n $url ]] || { echo "release.sh: can't read pkgver and url from $src/PKGBUILD" >&2; exit 1; }
tarball=$url/archive/v$pkgver.tar.gz
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
if [[ -n ${RELEASE_TARBALL:-} ]]; then
  cp -- "$RELEASE_TARBALL" "$tmp"
else
  curl -fsSL -o "$tmp" "$tarball" || { echo "release.sh: can't download $tarball (is v$pkgver tagged and pushed?)" >&2; exit 1; }
fi
sum=$(sha256sum "$tmp" | cut -d' ' -f1)

mkdir -p "$out"
# The tarball goes first in both arrays; the single-quoted $... is for the PKGBUILD, not here.
# shellcheck disable=SC2016
sed -e 's|^source=(|source=("$pkgname-$pkgver.tar.gz::$url/archive/v$pkgver.tar.gz"\n  |' \
  -e "s|^sha256sums=(|sha256sums=('$sum'\\n  |" "$src/PKGBUILD" >"$out/PKGBUILD"
[[ $(grep -c "archive/v\$pkgver.tar.gz\"\|'$sum'" "$out/PKGBUILD") == 2 ]] ||
  { echo "release.sh: the source=( and sha256sums=( lines in $src/PKGBUILD weren't found" >&2; exit 1; }
cp "$src/mac-remote.install" "$out/"
(cd "$out" && makepkg --printsrcinfo >.SRCINFO)
echo "wrote $out for v$pkgver (sha256 $sum)"
