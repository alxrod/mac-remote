#!/usr/bin/env bash
# Run every test. Sealed and offline: a scratch HOME, fakes first on PATH, and guards that block
# the real omarchy*, hypr*, systemctl, tailscale, keyring and viewer commands (test/lib.sh).
# Needs bash, jq and lua; python3 (the release manifest and installer tests) and makepkg (the AUR
# recipe's .SRCINFO) are optional.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

echo "-- mac-connect"
bash test/mac-connect.sh
echo "-- mac-remote enable / disable / status"
bash test/enable.sh
echo "-- hypr/mac-remote.lua"
lua test/mac-remote_test.lua
echo "-- packaging"
bash test/packaging.sh
echo "-- install.sh"
bash test/install.sh
echo "-- ci/release-manifest.py"
bash test/release.sh
