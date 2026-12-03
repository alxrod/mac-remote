# aarch64 build environment matching an Omarchy install on a channel, like ci/build.Dockerfile for
# x86_64. Omarchy on aarch64 is Arch Linux ARM: [core], [extra] and [alarm] from Omarchy's
# snapshot mirror of it (https://arm-<channel>-mirror.omarchy.org, and arm-mirror for edge), with
# [omarchy] (https://pkgs.omarchy.org/<channel>/aarch64, the same packaging key as x86_64) ahead
# of them, as in Omarchy's default/pacman/aarch64/pacman-<channel>.conf. Signatures are required;
# Arch Linux ARM's databases are unsigned, so its mirror is reached over HTTPS only.
#
# Base: menci/archlinuxarm, an Arch Linux ARM image rebuilt daily (base-devel has makepkg). Build
# it natively on an arm64 host (GitHub's ubuntu-24.04-arm, Apple Silicon).
FROM menci/archlinuxarm:base-devel

ARG OMARCHY_CHANNEL=rc
ARG OMARCHY_KEY=40DFB630FF42BCFFB047046CF0134EE680CAC571

# DisableSandbox: pacman's download sandbox (seccomp + alpm user) fails in some Docker setups.
# Package signatures are still verified; only the downloader sandbox is off.
RUN set -eu; \
    case "$OMARCHY_CHANNEL" in \
      stable) mirror='https://arm-stable-mirror.omarchy.org/$arch/$repo' ;; \
      rc)     mirror='https://arm-rc-mirror.omarchy.org/$arch/$repo' ;; \
      edge)   mirror='https://arm-mirror.omarchy.org/$arch/$repo' ;; \
      *) echo "unknown channel $OMARCHY_CHANNEL" >&2; exit 1 ;; \
    esac; \
    echo "Server = $mirror" > /etc/pacman.d/mirrorlist; \
    printf '%s\n' \
      '[options]' 'HoldPkg = pacman glibc' 'Architecture = auto' 'CheckSpace' \
      'ParallelDownloads = 5' 'DisableSandbox' \
      'SigLevel = Required DatabaseOptional' 'LocalFileSigLevel = Optional' '' \
      '[omarchy]' "Server = https://pkgs.omarchy.org/$OMARCHY_CHANNEL/\$arch" '' \
      '[core]' 'Include = /etc/pacman.d/mirrorlist' '' \
      '[extra]' 'Include = /etc/pacman.d/mirrorlist' '' \
      '[alarm]' 'Include = /etc/pacman.d/mirrorlist' > /etc/pacman.conf; \
    pacman-key --init; \
    pacman-key --populate archlinuxarm; \
    pacman-key --recv-keys "${OMARCHY_KEY}" --keyserver hkps://keys.openpgp.org; \
    pacman-key --lsign-key "${OMARCHY_KEY}"; \
    pacman -Syyuu --noconfirm --needed rust pkgconf lua jq binutils; \
    pacman -Scc --noconfirm; \
    # Arch Linux ARM's makepkg.conf writes .pkg.tar.xz; the release and installer expect .zst.
    sed -i "s/^PKGEXT=.*/PKGEXT='.pkg.tar.zst'/" /etc/makepkg.conf; \
    grep -qx "PKGEXT='.pkg.tar.zst'" /etc/makepkg.conf; \
    echo "$OMARCHY_CHANNEL" > /etc/mac-remote-build-channel

WORKDIR /src
