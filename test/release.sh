#!/usr/bin/env bash
# Tests for ci/release-manifest.py, which merges ci/build-release.sh's per-CPU fragments into the
# release's manifest.json and SHA256SUMS. Offline: fragments and stand-in packages in a scratch
# folder. (test/install.sh checks that install.sh reads what it writes.)
# Single-quoted $... below is meant for jq, not this shell.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v python3 >/dev/null 2>&1 || { echo "skip: python3 is not installed"; exit 0; }
merge=$repo/ci/release-manifest.py
seal

# fragment DIR ARCH VERSION: a stand-in package and its fragment, as build-release.sh writes them.
fragment() {
  local dir=$1 arch=$2 version=$3 file
  file=mac-remote-$version-$arch.pkg.tar.zst
  mkdir -p "$dir"
  echo "mac-remote $version built for $arch" >"$dir/$file"
  jq -n --arg arch "$arch" --arg version "$version" --arg file "$file" \
    --arg sha "$(sha256sum "$dir/$file" | cut -d' ' -f1)" --argjson size "$(stat -c %s "$dir/$file")" \
    '{arch: $arch, packages: [{name: "mac-remote", version: $version, arch: $arch, file: $file, sha256: $sha, size: $size}]}' \
    >"$dir/fragment-$arch.json"
}
merge_ok() { python3 "$merge" "$@" >"$FAKE/out" 2>&1 || { echo "release-manifest.py failed:"; cat "$FAKE/out"; return 1; }; }
merge_fails() { ! python3 "$merge" "$@" >"$FAKE/out" 2>&1; }
said() { has "$1" "$FAKE/out"; }
jq_true() { jq -e "$1" "$2" >/dev/null; } # jq_true FILTER FILE

dist=$FAKE/dist
fragment "$dist/aarch64" aarch64 0.1.0-1
fragment "$dist/x86_64" x86_64 0.1.0-1
printf '#!/usr/bin/env bash\necho install\n' >"$FAKE/install.sh"
out=$FAKE/release
m=$out/manifest.json

check "merge: succeeds" merge_ok --out "$out" --tag v0.1.0 --version 0.1.0-1 --asset "$FAKE/install.sh" \
  "$dist/aarch64/fragment-aarch64.json" "$dist/x86_64/fragment-x86_64.json"
check "manifest: format 1, name, tag, version, created" \
  jq_true '.format == 1 and .name == "mac-remote" and .tag == "v0.1.0" and .version == "0.1.0-1" and (.created | test("^[0-9-]+T[0-9:]+Z$"))' "$m"
check "manifest: one package per CPU, x86_64 first" eq "$(jq -r '[.packages[].arch] | join(" ")' "$m")" "x86_64 aarch64"
check "manifest: each package has exactly name, version, arch, file, sha256, size" \
  jq_true 'all(.packages[]; keys == ["arch", "file", "name", "sha256", "size", "version"])' "$m"
check "manifest: the sums and sizes are the packages'" \
  bash -c 'cd "$1" && jq -r ".packages[] | \"\(.sha256)  \(.file)\"" manifest.json | sha256sum -c --quiet - &&
    jq -r ".packages[] | \"\(.size) \(.file)\"" manifest.json | while read -r s f; do [[ $(stat -c %s "$f") == "$s" ]] || exit 1; done' _ "$out"
check "the packages are copied next to it" eq "$(cd "$out" && find . -name '*.pkg.tar.zst' | LC_ALL=C sort | tr '\n' ' ')" \
  "./mac-remote-0.1.0-1-aarch64.pkg.tar.zst ./mac-remote-0.1.0-1-x86_64.pkg.tar.zst "
check "SHA256SUMS lists both packages and install.sh" eq "$(awk '{print $2}' "$out/SHA256SUMS" | tr '\n' ' ')" \
  "install.sh mac-remote-0.1.0-1-aarch64.pkg.tar.zst mac-remote-0.1.0-1-x86_64.pkg.tar.zst "
check "SHA256SUMS checks out" bash -c 'cp "$1" "$2/" && cd "$2" && sha256sum -c --quiet SHA256SUMS' _ "$FAKE/install.sh" "$out"

# What it refuses ------------------------------------------------------------------------------
both=("$dist/aarch64/fragment-aarch64.json" "$dist/x86_64/fragment-x86_64.json")
check "a release of another version: refused" merge_fails --out "$FAKE/bad1" --tag v0.2.0 --version 0.2.0-1 "${both[@]}"
check "and says which" said "is version 0.1.0-1, the release is 0.2.0-1"
check "one CPU missing: refused" merge_fails --out "$FAKE/bad2" --tag v0.1.0 --version 0.1.0-1 "$dist/x86_64/fragment-x86_64.json"
check "and says which" said "no package for aarch64"
check "the same CPU twice: refused" merge_fails --out "$FAKE/bad3" --tag v0.1.0 --version 0.1.0-1 "${both[@]}" "$dist/x86_64/fragment-x86_64.json"
check "and says so" said "a second package for x86_64"

f=$dist/x86_64/fragment-x86_64.json
cp "$f" "$FAKE/fragment.orig"
jq '.packages[0].file = "../mac-remote.pkg.tar.zst"' "$FAKE/fragment.orig" >"$f"
check "a path for a file name: refused" merge_fails --out "$FAKE/bad4" --tag v0.1.0 --version 0.1.0-1 "${both[@]}"
check "and says so" said "unexpected file name"
jq '.packages[0].arch = "armv7h"' "$FAKE/fragment.orig" >"$f"
check "another CPU: refused" merge_fails --out "$FAKE/bad5" --tag v0.1.0 --version 0.1.0-1 "${both[@]}"
cp "$FAKE/fragment.orig" "$f"
echo changed >>"$dist/x86_64/mac-remote-0.1.0-1-x86_64.pkg.tar.zst"
check "a package that isn't its fragment's sha256: refused" merge_fails --out "$FAKE/bad6" --tag v0.1.0 --version 0.1.0-1 "${both[@]}"
check "and says so" said "its sha256 or size isn't the fragment's"
check "a refused merge writes no manifest" eq "$(find "$FAKE"/bad* -name manifest.json | wc -l | tr -d ' ')" 0

finish
