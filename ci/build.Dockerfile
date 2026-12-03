# x86_64 build environment matching an Omarchy install on a channel: the Arch snapshot mirror and
# Omarchy package server that `omarchy-channel-set <channel>` configures (Omarchy's
# default/pacman/pacman-<channel>.conf), with [omarchy] ahead of [core] as on a real install.
# Building against the channel's snapshot, not today's Arch, keeps openssc from needing a newer
# glibc than Omarchy users have. Signatures are required. ci/build-aarch64.Dockerfile is the
# aarch64 one; ci/build-release.sh builds and runs both.
#
# rc is the default: mac-remote needs Hyprland's Lua config (0.57), which stable doesn't ship yet.
FROM archlinux:base-devel

ARG OMARCHY_CHANNEL=rc
ARG OMARCHY_KEY=40DFB630FF42BCFFB047046CF0134EE680CAC571

# DisableSandbox: pacman's download sandbox (seccomp + alpm user) fails in some Docker setups.
# Package signatures are still verified; only the downloader sandbox is off.
RUN set -eu; \
    case "$OMARCHY_CHANNEL" in \
      stable) mirror='https://stable-mirror.omarchy.org/$repo/os/$arch'; pkgs='https://pkgs.omarchy.org/stable/$arch' ;; \
      rc)     mirror='https://rc-mirror.omarchy.org/$repo/os/$arch';     pkgs='https://pkgs.omarchy.org/rc/$arch' ;; \
      edge)   mirror='https://mirror.omarchy.org/$repo/os/$arch';        pkgs='https://pkgs.omarchy.org/edge/$arch' ;; \
      *) echo "unknown channel $OMARCHY_CHANNEL" >&2; exit 1 ;; \
    esac; \
    echo "Server = $mirror" > /etc/pacman.d/mirrorlist; \
    sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf; \
    sed -i "0,/^\[core\]/s||[omarchy]\nSigLevel = Required DatabaseOptional\nServer = $pkgs\n\n[core]|" /etc/pacman.conf; \
    pacman-key --init; \
    pacman-key --populate archlinux; \
    pacman-key --recv-keys "${OMARCHY_KEY}" --keyserver hkps://keys.openpgp.org; \
    pacman-key --lsign-key "${OMARCHY_KEY}"; \
    pacman -Syyuu --noconfirm --needed rust pkgconf lua jq binutils; \
    pacman -Scc --noconfirm; \
    echo "$OMARCHY_CHANNEL" > /etc/mac-remote-build-channel

WORKDIR /src
