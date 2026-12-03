#!/usr/bin/env bash
# Install mac-remote on Omarchy: control a Mac through macOS Screen Sharing.
#
#   curl -fsSL https://github.com/alxrod/mac-remote/releases/latest/download/install.sh | bash
#   curl -fsSLO https://github.com/alxrod/mac-remote/releases/latest/download/install.sh
#   less install.sh && bash install.sh
#
# It downloads the latest release's manifest.json, then the package built for this CPU (x86_64 or
# aarch64), checks its sha256 against the manifest and installs it with one `sudo pacman -U`.
# Then it runs `mac-remote enable` as you, which adds Remote to the Omarchy menu, loads the
# Hyprland module and enables the shell plugin. Run it again to update.
#
# Options:
#   --version V   install release V (0.1.0 or v0.1.0) instead of the latest
#   --no-enable   don't run `mac-remote enable` afterwards
#
# There are no signatures: the package is checked against the sha256 in manifest.json, which
# comes from the same GitHub release over HTTPS (SHA256SUMS lists the same sums).
#
# Overrides, for tests and mirrors: MAC_REMOTE_RELEASES_URL, the releases page whose
# latest/download/ and download/<tag>/ folders hold manifest.json and the packages;
# MAC_REMOTE_ARCH, the CPU.

# Everything is in functions, called on the last line: piped into bash, the whole script is read
# before any of it runs, so nothing that reads stdin can swallow the rest of it.

set -euo pipefail

RELEASES_URL=${MAC_REMOTE_RELEASES_URL:-https://github.com/alxrod/mac-remote/releases}
RELEASES_URL=${RELEASES_URL%/}
MANIFEST_FORMAT=1
# Hyprland's Lua config, which the module is written for, arrived in 0.57.
MIN_HYPRLAND=0.57

say() { printf 'mac-remote: %s\n' "$*"; }
warn() { printf 'mac-remote: %s\n' "$*" >&2; }
die() {
  printf 'mac-remote: %s\n' "$*" >&2
  exit 1
}

usage() {
  sed -n '2,/^$/p' "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null | sed 's/^# \{0,1\}//'
  echo "Usage: install.sh [--version V] [--no-enable]"
}

# vercmp is pacman's; sort -V stands in where it isn't.
version_cmp() { # A B: prints -1, 0 or 1
  if command -v vercmp >/dev/null 2>&1; then
    vercmp "$1" "$2"
  elif [[ $1 == "$2" ]]; then
    echo 0
  elif [[ $(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1) == "$1" ]]; then
    echo -1
  else
    echo 1
  fi
}

installed_version() { # PACKAGE: its installed version-pkgrel, or nothing (and success)
  { pacman -Q "$1" 2>/dev/null || true; } | awk 'NR == 1 { print $2 }'
}

# Refuses, with the reason, anything the package can't work on.
check_system() {
  [[ $(id -u) != 0 ]] || die "run this as your own user, not root: it asks for sudo when it installs, and enables mac-remote for you"
  command -v pacman >/dev/null 2>&1 || die "this isn't Arch Linux (no pacman). mac-remote is an add-on for Omarchy: https://omarchy.org"
  case $ARCH in
    x86_64 | aarch64) ;;
    *) die "there is no mac-remote package for $ARCH; it runs on x86_64 and aarch64" ;;
  esac
  local tool
  for tool in curl jq sha256sum sudo; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is needed (sudo pacman -S ${tool/sha256sum/coreutils})"
  done
  [[ -n $(installed_version omarchy) ]] ||
    die "this isn't Omarchy (pacman doesn't list the omarchy package). mac-remote is an add-on for Omarchy: https://omarchy.org"
  local hypr
  hypr=$(installed_version hyprland)
  [[ -n $hypr ]] || die "Hyprland isn't installed"
  hypr=${hypr%-*}
  hypr=${hypr#*:}
  if [[ $(version_cmp "$hypr" "$MIN_HYPRLAND") == -1 ]]; then
    die "Hyprland $hypr is older than the $MIN_HYPRLAND mac-remote needs (its Lua config). Omarchy's rc channel ships it: switch with 'omarchy-channel-set rc', update, and run this again"
  fi
}

fetch() { # URL FILE
  curl -fsSL --retry 2 --connect-timeout 15 -o "$2" "$1"
}

# The release's manifest.json, in $MANIFEST; the package for this CPU in $ENTRY.
load_manifest() {
  MANIFEST=$WORK/manifest.json
  fetch "$RELEASE_URL/manifest.json" "$MANIFEST" ||
    die "couldn't download $RELEASE_URL/manifest.json${TAG:+ (is $TAG a mac-remote release?)}"
  local format
  format=$(jq -r '.format // empty' "$MANIFEST" 2>/dev/null) || format=""
  [[ $format == "$MANIFEST_FORMAT" ]] ||
    die "$RELEASE_URL/manifest.json isn't a manifest this installer reads (format '${format:-none}'); download the latest install.sh"
  RELEASE_TAG=$(jq -r '.tag' "$MANIFEST")
  ENTRY=$(jq -c --arg arch "$ARCH" '[.packages[]? | select(.name == "mac-remote" and .arch == $arch)] | first // empty' "$MANIFEST")
  [[ -n $ENTRY ]] || die "the $RELEASE_TAG release has no mac-remote package for $ARCH"
  VERSION=$(jq -r '.version' <<<"$ENTRY")
}

# Downloads the entry's file into $WORK and checks its sha256; sets PACKAGE to its path. (Not in
# $(...): die has to end the script, not a subshell.)
download_verified() {
  local file sha url actual
  file=$(jq -r '.file' <<<"$ENTRY")
  sha=$(jq -r '.sha256' <<<"$ENTRY")
  # Only a plain package file name: it becomes a path here and a URL below.
  [[ $file =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*\.pkg\.tar\.zst$ ]] || die "the manifest names an unexpected file: $file"
  [[ $sha =~ ^[0-9a-f]{64}$ ]] || die "the manifest has no sha256 for $file"
  url=$RELEASE_URL/$file
  PACKAGE=$WORK/$file
  say "downloading $file"
  fetch "$url" "$PACKAGE" || die "couldn't download $url"
  actual=$(sha256sum "$PACKAGE" | cut -d' ' -f1)
  if [[ $actual != "$sha" ]]; then
    rm -f "$PACKAGE"
    die "$file doesn't match the sha256 in the manifest (expected $sha, got $actual); nothing was installed"
  fi
}

# Installs the release's package unless that version (or, for the latest release, a newer one)
# is installed already.
install_package() {
  local installed
  installed=$(installed_version mac-remote)
  if [[ -n $installed ]]; then
    case $(version_cmp "$installed" "$VERSION") in
      0)
        say "mac-remote $installed is already installed"
        return 0
        ;;
      1)
        if [[ -z $TAG ]]; then
          say "mac-remote $installed is installed, newer than the latest release ($VERSION); leaving it"
          return 0
        fi
        ;;
    esac
  fi
  download_verified
  say "installing mac-remote $VERSION${installed:+ (replacing $installed)}"
  sudo pacman -U --noconfirm --needed "$PACKAGE" </dev/null || die "pacman couldn't install $(basename "$PACKAGE"); nothing else was changed"
}

main() {
  ARCH=${MAC_REMOTE_ARCH:-$(uname -m)}
  TAG="" ENABLE=1
  while (($#)); do
    case $1 in
      --version)
        [[ -n ${2:-} ]] || { usage >&2; return 2; }
        TAG=v${2#v}
        shift
        ;;
      --version=*)
        TAG=${1#--version=}
        TAG=v${TAG#v}
        ;;
      --no-enable) ENABLE=0 ;;
      -h | --help) usage; return 0 ;;
      *) usage >&2; return 2 ;;
    esac
    shift
  done
  [[ -z $TAG || $TAG =~ ^v[0-9][A-Za-z0-9._+-]*$ ]] || die "--version wants a release such as 0.1.0, not '${TAG#v}'"
  if [[ -n $TAG ]]; then
    RELEASE_URL=$RELEASES_URL/download/$TAG
  else
    RELEASE_URL=$RELEASES_URL/latest/download
  fi
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/mac-remote-install.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT

  check_system
  load_manifest
  install_package
  if ((!ENABLE)); then
    say "installed. Run 'mac-remote enable' to turn it on for your user."
    return 0
  fi
  # As this user: enable only writes in your home, and reloads Hyprland.
  if ! mac-remote enable </dev/null; then
    warn "installed, but 'mac-remote enable' didn't finish; run it again from your desktop once the Omarchy shell is running"
    return 1
  fi
  cat <<EOF

mac-remote $VERSION is installed and enabled. Next:
  1. On the Mac: System Settings → General → Sharing → turn on Screen Sharing.
  2. Here: press Super+Shift+R (or Super+Space → Remote) and choose ＋ Add Mac….
     Your Macs on Tailscale are listed; or type an address (host or user@host).
  3. The first connection asks for the Mac's login password once and keeps it in the keyring.
Fullscreen the Mac's window (Super+F) to send every key to it. 'mac-remote status' shows the setup.
EOF
}

main "$@"
