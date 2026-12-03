#!/usr/bin/env bash
# Build mac-remote's release package for one CPU, for install.sh to download.
#
#   ci/build-release.sh <arch> <outdir>
#
#   arch     x86_64 or aarch64; the host runs it natively (GitHub's ubuntu-latest and
#            ubuntu-24.04-arm), or under emulation, slowly
#   outdir   gets mac-remote-<pkgver>-<pkgrel>-<arch>.pkg.tar.zst, fragment-<arch>.json (its
#            manifest entry, for ci/release-manifest.py), contents-<arch>.txt (the files in it)
#            and makepkg-<arch>.log
#
# On the host it builds the image (ci/build.Dockerfile for x86_64, ci/build-aarch64.Dockerfile for
# aarch64: Omarchy's rc channel; FRESH_IMAGE=1 rebuilds it) and runs itself in it with the repo at
# /src (read-only) and outdir at /out. Inside, it copies the checkout, checks that each runtime
# dependency is in the channel's repositories, and runs makepkg as an unprivileged user on
# packaging/PKGBUILD, which builds the checkout: no tag or tarball is needed.
set -euo pipefail

(($# == 2)) || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
arch=$1 outdir=$2
case $arch in
  x86_64) platform=linux/amd64 dockerfile=build.Dockerfile machine='X86-64' ;;
  aarch64) platform=linux/arm64 dockerfile=build-aarch64.Dockerfile machine='AArch64' ;;
  *) echo "build-release.sh: unknown arch $arch (x86_64 or aarch64)" >&2; exit 2 ;;
esac
image=mac-remote-build:$arch

# ---- host: the image, then this script inside it
if [[ ! -f /etc/mac-remote-build-channel ]]; then
  root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
  command -v docker >/dev/null || { echo "build-release.sh: needs docker" >&2; exit 1; }
  if [[ ${FRESH_IMAGE:-} == 1 ]] || ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build --pull --platform "$platform" -t "$image" -f "$root/ci/$dockerfile" "$root/ci"
  fi
  mkdir -p "$outdir"
  outdir=$(cd -- "$outdir" && pwd)
  exec docker run --rm --platform "$platform" -v "$root:/src:ro" -v "$outdir:/out" "$image" \
    bash /src/ci/build-release.sh "$arch" /out
fi

# ---- container
fail() { echo "build-release.sh: $*" >&2; exit 1; }
[[ $(uname -m) == "$arch" ]] || fail "this image is $(uname -m), not $arch"
mkdir -p "$outdir"
channel=$(cat /etc/mac-remote-build-channel)

# What the channel serves now, not what it served when the image was built.
pacman -Syu --noconfirm >/tmp/pacman-syu.log 2>&1 || { tail -n 30 /tmp/pacman-syu.log; exit 1; }

useradd -m builder >/dev/null 2>&1 || true
work=/tmp/release
src=$work/mac-remote
rm -rf "$work" && mkdir -p "$src"
# The checkout without git, builds, packages or outdirs (out/ by convention) left in it.
tar -C /src --exclude=./.git --exclude=./out --exclude=./packaging/src --exclude=./packaging/pkg \
  --exclude='./packaging/*.tar.*' --exclude='*.pkg.tar.*' -cf - . | tar -C "$src" -xf -
[[ -f $src/packaging/PKGBUILD ]] || fail "no packaging/PKGBUILD in the source"
chown -R builder "$work"

pkgver=$(sed -n 's/^pkgver=//p' "$src/packaging/PKGBUILD")
pkgrel=$(sed -n 's/^pkgrel=//p' "$src/packaging/PKGBUILD")
version=$pkgver-$pkgrel
echo "mac-remote $version for $arch, against Omarchy's $channel channel"

srcinfo=$(su builder -c "cd '$src/packaging' && makepkg --printsrcinfo")
srcinfo_list() { # KEY...: the values of these .SRCINFO keys, without version constraints
  local keys
  keys=$(IFS='|'; echo "$*")
  sed -En "s/^[[:space:]]*($keys) = //p" <<<"$srcinfo" | sed 's/[<>=].*//' | sort -u
}

# Every runtime dependency must be a package the channel serves (hyprland and omarchy come from
# [omarchy]), or pacman -U refuses the package on users' machines. They aren't installed: the
# build doesn't need them, and omarchy would pull in a whole desktop.
missing=()
while read -r dep; do
  pacman -Si "$dep" >/dev/null 2>&1 || missing+=("$dep")
done < <(srcinfo_list depends)
((${#missing[@]} == 0)) || fail "not in the $channel channel's repositories for $arch: ${missing[*]}"

mapfile -t build_deps < <(srcinfo_list makedepends checkdepends)
pacman -S --needed --noconfirm --asdeps "${build_deps[@]}" >/dev/null

echo "== makepkg"
log=$outdir/makepkg-$arch.log
su builder -c "cd '$src/packaging' && makepkg -f --noconfirm --nodeps" >"$log" 2>&1 || {
  tail -n 80 "$log"
  fail "makepkg failed (the whole log is $log)"
}
built=$src/packaging/mac-remote-$version-$arch.pkg.tar.zst
[[ -f $built ]] || fail "makepkg didn't write $(basename "$built"): $(ls "$src/packaging")"

# What the package holds, checked against where install.sh's users and mac-remote expect it.
# (grep into /dev/null, not grep -q: under pipefail, grep -q closing the pipe early fails bsdtar.)
contents=$outdir/contents-$arch.txt
bsdtar -tf "$built" | LC_ALL=C sort >"$contents"
for f in usr/bin/mac-remote usr/bin/mac-connect usr/lib/mac-remote/openssc usr/share/mac-remote/mac-remote.lua \
  usr/share/mac-remote/plugin/manifest.json usr/share/licenses/mac-remote/openssc-LICENSE; do
  grep -qx "$f" "$contents" || fail "the package has no /$f"
done
bsdtar -xOf "$built" usr/lib/mac-remote/openssc >/tmp/openssc
readelf -h /tmp/openssc | grep -E "Machine:.*$machine" >/dev/null || fail "openssc isn't an $arch binary"
# The build's paths are remapped out of openssc (PKGBUILD build()).
if grep -aE '/tmp/release|/home/builder' /tmp/openssc >/dev/null; then
  fail "openssc carries build paths: $(grep -aoE '(/tmp/release|/home/builder)[^[:space:]]*' /tmp/openssc | sort -u | head -n 5 | tr '\n' ' ')"
fi

file=$outdir/$(basename "$built")
cp "$built" "$file"
jq -n --arg arch "$arch" --arg version "$version" --arg file "$(basename "$file")" \
  --arg sha "$(sha256sum "$file" | cut -d' ' -f1)" --argjson size "$(stat -c %s "$file")" \
  '{arch: $arch, packages: [{name: "mac-remote", version: $version, arch: $arch, file: $file,
    sha256: $sha, size: $size}]}' >"$outdir/fragment-$arch.json"
# The files are root's in here; the host's user should be able to clean them up.
chmod a+rw "$outdir"/* 2>/dev/null || true
echo
cat "$outdir/fragment-$arch.json"
