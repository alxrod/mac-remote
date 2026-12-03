#!/usr/bin/env bash
# Tests for install.sh, sealed (see lib.sh): a scratch HOME, and fake curl, pacman, sudo, id and
# mac-remote first on PATH, ahead of lib.sh's guards (which block the real sudo, pacman and
# mac-remote). The fake curl serves a fake release from a folder and reaches no network; the fake
# pacman keeps its installed packages in $FAKE/pkgdb. The release is made the way the release
# workflow makes it, with ci/release-manifest.py, so install.sh is tested against its output.
# Single-quoted $... below is meant for the fakes, not this shell.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
installer=$repo/install.sh
command -v python3 >/dev/null 2>&1 || { echo "skip: python3 is not installed (ci/release-manifest.py)"; exit 0; }
releases_url=https://releases.test/alxrod/mac-remote/releases

fake() { # NAME BODY: a command in $bin that logs "NAME args" to $FAKE/calls, then runs BODY
  printf '#!/usr/bin/env bash\necho "%s $*" >>"$FAKE/calls"\n%s\n' "$1" "$2" >"$bin/$1"
  chmod +x "$bin/$1"
}

# release DIR VERSION TAG: packages for x86_64 and aarch64, manifest.json and SHA256SUMS in DIR.
# A fake package is name= and version= lines, which the fake pacman reads.
release() {
  local dir=$1 version=$2 tag=$3 dist=$FAKE/dist/$3 arch file
  for arch in x86_64 aarch64; do
    mkdir -p "$dist/$arch"
    file=mac-remote-$version-$arch.pkg.tar.zst
    printf 'name=mac-remote\nversion=%s\narch=%s\n' "$version" "$arch" >"$dist/$arch/$file"
    jq -n --arg arch "$arch" --arg version "$version" --arg file "$file" \
      --arg sha "$(sha256sum "$dist/$arch/$file" | cut -d' ' -f1)" --argjson size "$(stat -c %s "$dist/$arch/$file")" \
      '{arch: $arch, packages: [{name: "mac-remote", version: $version, arch: $arch, file: $file, sha256: $sha, size: $size}]}' \
      >"$dist/$arch/fragment-$arch.json"
  done
  python3 "$repo/ci/release-manifest.py" --out "$dir" --tag "$tag" --version "$version" \
    --asset "$installer" "$dist"/*/fragment-*.json >/dev/null || { echo "can't make the fixture release"; exit 1; }
  cp "$installer" "$dir/install.sh"
}

# new_machine: a fresh seal, the fakes, and an Omarchy machine (Hyprland 0.57.2) without
# mac-remote. The GitHub releases page is $FAKE/releases.
new_machine() {
  seal
  unset FAKE_UID PACMAN_FAILS ENABLE_FAILS
  bin=$FAKE/bin
  mkdir -p "$bin" "$FAKE/pkgdb"
  fake curl '
out="" url=""
while (($#)); do
  case $1 in -o) out=$2; shift ;; http*) url=$1 ;; esac
  shift
done
prefix=${MAC_REMOTE_RELEASES_URL%/}/
[[ $url == "$prefix"* ]] || { echo "fake curl: no network for $url" >&2; exit 6; }
src=$FAKE/releases/${url#"$prefix"}
[[ -f $src ]] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
if [[ -n $out ]]; then cp "$src" "$out"; else cat "$src"; fi'
  fake pacman '
case $1 in
  -Q) [[ -f $FAKE/pkgdb/$2 ]] || { echo "error: package '\''$2'\'' was not found" >&2; exit 1; }
      echo "$2 $(cat "$FAKE/pkgdb/$2")" ;;
  -U) [[ -z ${PACMAN_FAILS:-} ]] || exit 1
      for f in "$@"; do
        [[ $f == *.pkg.tar.zst ]] || continue
        sed -n "s/^version=//p" "$f" >"$FAKE/pkgdb/$(sed -n "s/^name=//p" "$f")"
      done ;;
  *) exit 1 ;;
esac'
  fake sudo 'while [[ ${1:-} == -* ]]; do shift; done; exec "$@"'
  fake mac-remote '[[ -z ${ENABLE_FAILS:-} ]] || exit 1; echo "mac-remote enabled."'
  fake id 'echo "${FAKE_UID:-1000}"'
  export PATH=$bin:$PATH MAC_REMOTE_RELEASES_URL=$releases_url MAC_REMOTE_ARCH=x86_64
  # Nothing runs unless every fake is executable and is what the installer will find.
  local cmd
  for cmd in curl pacman sudo mac-remote id; do
    [[ -x $bin/$cmd && $(command -v "$cmd") == "$bin/$cmd" ]] ||
      { echo "not sealed: $cmd is $(command -v "$cmd"), not the fake; stopping"; exit 1; }
  done
  echo 4.6.0-1 >"$FAKE/pkgdb/omarchy"
  echo 0.57.2-12 >"$FAKE/pkgdb/hyprland"
  release "$FAKE/releases/latest/download" 0.1.0-1 v0.1.0
  release "$FAKE/releases/download/v0.1.0" 0.1.0-1 v0.1.0
  release "$FAKE/releases/download/v0.0.9" 0.0.9-1 v0.0.9
}
run() { "$@" >"$FAKE/out" 2>&1; }
installer_ok() { run bash "$installer" "$@" || { echo "install.sh $* failed:"; cat "$FAKE/out"; return 1; }; }
installer_fails() { ! run bash "$installer" "$@"; }
installed() { [[ $(cat "$FAKE/pkgdb/mac-remote" 2>/dev/null) == "$1" ]]; }
not_installed() { [[ ! -e $FAKE/pkgdb/mac-remote ]]; }
n_calls() { grep -cE -- "^$1" "$FAKE/calls" || true; } # n_calls REGEX: calls starting with it
called() { [[ $(n_calls "$1") -ge 1 ]]; }
not_called() { [[ $(n_calls "$1") == 0 ]]; }
said() { has "$1" "$FAKE/out"; }
no_sudo() { not_called sudo && not_called 'pacman -U'; }

# A fresh install, piped from curl as on the website ------------------------------------------
new_machine
check "piped from curl: succeeds" bash -c 'curl -fsSL "$1/latest/download/install.sh" | bash >"$FAKE/out" 2>&1' _ "$releases_url"
check "it fetched the latest release's manifest" called "curl .* $releases_url/latest/download/manifest.json\$"
check "it downloaded the x86_64 package" called "curl .*/latest/download/mac-remote-0.1.0-1-x86_64.pkg.tar.zst\$"
check "and not the aarch64 one" not_called "curl .*aarch64"
check "one sudo, for pacman -U --noconfirm --needed" eq "$(n_calls 'sudo '):$(n_calls 'sudo pacman -U --noconfirm --needed /')" 1:1
check "without --ask" not_called 'sudo .*--ask'
check "pacman -U gets the downloaded package" called 'pacman -U --noconfirm --needed /.*/mac-remote-install\.[^/]+/mac-remote-0.1.0-1-x86_64\.pkg\.tar\.zst$'
check "the package is installed" installed 0.1.0-1
check "mac-remote enable runs once, as the user" eq "$(grep '^mac-remote ' "$FAKE/calls")" "mac-remote enable"
check "not through sudo" not_called 'sudo mac-remote'
check "it says what to do next" said "choose ＋ Add Mac"
check "it says it is installed" said "mac-remote 0.1.0-1 is installed and enabled"
check "its download folder is removed" eq "$(find "$TMPDIR" -name 'mac-remote-install.*' | wc -l | tr -d ' ')" 0

# Already installed ---------------------------------------------------------------------------
: >"$FAKE/calls"
check "again: succeeds" installer_ok
check "again: says it is already installed" said "mac-remote 0.1.0-1 is already installed"
check "again: nothing downloaded or installed" eq "$(n_calls 'curl .*pkg\.tar\.zst'):$(n_calls sudo)" 0:0
check "again: enable still runs (it refreshes the plugin)" called 'mac-remote enable'

# An update ------------------------------------------------------------------------------------
new_machine
echo 0.0.9-1 >"$FAKE/pkgdb/mac-remote"
check "update: succeeds" installer_ok
check "update: says what it replaces" said "installing mac-remote 0.1.0-1 (replacing 0.0.9-1)"
check "update: installs the latest" installed 0.1.0-1

# Newer than the latest release (built from a checkout): left alone ----------------------------
new_machine
echo 0.2.0-1 >"$FAKE/pkgdb/mac-remote"
check "newer installed: succeeds" installer_ok
check "newer installed: left as it is" eq "$(installed 0.2.0-1 && echo y):$(n_calls sudo)" y:0
check "newer installed: says so" said "newer than the latest release"

# --version -----------------------------------------------------------------------------------
new_machine
check "--version 0.0.9: succeeds" installer_ok --version 0.0.9
check "--version: fetches that tag's manifest" called "curl .* $releases_url/download/v0.0.9/manifest.json\$"
check "--version: installs that version" installed 0.0.9-1
check "--version=v0.1.0 takes a v too" installer_ok --version=v0.1.0
check "--version=v0.1.0 installs it over 0.0.9" installed 0.1.0-1
check "--version of a release that doesn't exist: fails" installer_fails --version 9.9.9
check "and says which" said "is v9.9.9 a mac-remote release?"
check "--version with nonsense: refused" installer_fails --version '../x'

# aarch64 --------------------------------------------------------------------------------------
new_machine
check "aarch64: succeeds" env MAC_REMOTE_ARCH=aarch64 bash "$installer" >"$FAKE/out" 2>&1
check "aarch64: gets the aarch64 package" called 'pacman -U .*/mac-remote-0.1.0-1-aarch64\.pkg\.tar\.zst$'
check "aarch64: and not the x86_64 one" not_called 'curl .*x86_64'

# --no-enable ---------------------------------------------------------------------------------
new_machine
check "--no-enable: succeeds" installer_ok --no-enable
check "--no-enable: installed" installed 0.1.0-1
check "--no-enable: enable doesn't run" not_called 'mac-remote enable'
check "--no-enable: says to run it" said "Run 'mac-remote enable'"

# A CPU with no package ------------------------------------------------------------------------
new_machine
check "armv7l: refused" bash -c '! MAC_REMOTE_ARCH=armv7l bash "$1" >"$FAKE/out" 2>&1' _ "$installer"
check "armv7l: says why" said "no mac-remote package for armv7l; it runs on x86_64 and aarch64"
check "armv7l: nothing downloaded or installed" eq "$(n_calls curl):$(n_calls sudo)" 0:0

# A release without this CPU's package ---------------------------------------------------------
new_machine
m=$FAKE/releases/latest/download/manifest.json
jq '.packages |= map(select(.arch != "x86_64"))' "$m" >"$m.new" && mv "$m.new" "$m"
check "no package for this CPU in the release: fails" installer_fails
check "and says so" said "the v0.1.0 release has no mac-remote package for x86_64"
check "and installs nothing" no_sudo

# A package that doesn't match its sha256 -------------------------------------------------------
new_machine
echo tampered >>"$FAKE/releases/latest/download/mac-remote-0.1.0-1-x86_64.pkg.tar.zst"
check "bad checksum: fails" installer_fails
check "bad checksum: names the file" said "mac-remote-0.1.0-1-x86_64.pkg.tar.zst doesn't match the sha256 in the manifest"
check "bad checksum: nothing installed, nothing enabled" eq "$(not_installed && no_sudo && not_called 'mac-remote enable' && echo clean)" clean

# A manifest naming a path instead of a package file ------------------------------------------
new_machine
m=$FAKE/releases/latest/download/manifest.json
jq '.packages[0].file = "../../evil.pkg.tar.zst"' "$m" >"$m.new" && mv "$m.new" "$m"
check "a manifest with a path for a file: refused" installer_fails
check "and says so" said "unexpected file"
check "and installs nothing" no_sudo

# Root ----------------------------------------------------------------------------------------
new_machine
check "as root: refused" bash -c '! FAKE_UID=0 bash "$1" >"$FAKE/out" 2>&1' _ "$installer"
check "as root: says to run it as the user" said "run this as your own user, not root"
check "as root: nothing fetched or installed" eq "$(n_calls curl):$(n_calls sudo)" 0:0

# Other systems it refuses ---------------------------------------------------------------------
new_machine
rm "$FAKE/pkgdb/omarchy"
check "not Omarchy: refused" installer_fails
check "not Omarchy: says why" said "this isn't Omarchy"
new_machine
echo 0.56.2-4 >"$FAKE/pkgdb/hyprland"
check "Hyprland 0.56: refused" installer_fails
check "Hyprland 0.56: points at the rc channel" said "omarchy-channel-set rc"
check "Hyprland 0.56: nothing installed" no_sudo
new_machine
rm -r "$FAKE/releases/latest"
check "no release: fails" installer_fails
check "no release: names the manifest" said "couldn't download $releases_url/latest/download/manifest.json"

# Failures after the download -----------------------------------------------------------------
new_machine
check "pacman fails: the installer fails" bash -c '! PACMAN_FAILS=1 bash "$1" >"$FAKE/out" 2>&1' _ "$installer"
check "pacman fails: says so, and enables nothing" eq "$(said "pacman couldn't install" && not_called 'mac-remote enable' && echo y)" y
new_machine
check "enable fails: the installer fails" bash -c '! ENABLE_FAILS=1 bash "$1" >"$FAKE/out" 2>&1' _ "$installer"
check "enable fails: the package stays, and it says to run enable again" \
  eq "$(installed 0.1.0-1 && said "run it again from your desktop" && echo y)" y

# Options -------------------------------------------------------------------------------------
new_machine
check "--help prints the options and succeeds" eq "$(bash "$installer" --help | grep -c -- '--no-enable')" 2
check "an unknown option is a usage error" eq "$(bash "$installer" --bogus >/dev/null 2>&1; echo $?)" 2
check "options do nothing else" eq "$(n_calls curl):$(n_calls sudo)" 0:0

finish
