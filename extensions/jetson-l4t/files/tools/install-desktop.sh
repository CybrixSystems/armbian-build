#!/bin/bash
# Optional KDE Plasma desktop.
#
# Armbian's own desktop machinery is NOT usable here: config/optional/
# architectures/arm64/_config/desktop/ has no `environments/` directory for any
# release (only amd64/trixie does), and `resolute` has no desktop config at all,
# so BUILD_DESKTOP=yes dies with "No desktop environments available for
# resolute/arm64" (lib/functions/configuration/config-desktop.sh:96).
#
# The base is a plain Ubuntu 26.04 rootfs, so Plasma comes straight from
# Ubuntu's archive instead. That bypasses Armbian's desktop layer entirely —
# no armbian-desktop tweaks, no Armbian wallpaper/theming.
#
# Wayland only, matching the graphics decision for this port: X11 on Tegra EGL
# is a documented dead end (NOTES/03-grafika-gbm-wayland.md).
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "=== Xavier: KDE Plasma (Wayland)"

# Same reason as install-tools.sh: earlier stages clean the apt index.
apt-get update

apt-get install -y --no-install-recommends \
	plasma-desktop \
	plasma-workspace-wayland \
	sddm \
	konsole dolphin \
	kde-config-sddm

# Wayland session only. Installing xserver-xorg would pull the X11 path that
# cannot work on Tegra EGL beyond CPU rendering via pixman.
cat > /etc/sddm.conf.d/10-xavier-wayland.conf <<'EOF'
# Tegra: Wayland only. The X11 session cannot use glamor on Tegra EGL
# (no dma-buf EGLImage as GL_TEXTURE_2D), leaving CPU rendering as the only
# option — not worth shipping.
[General]
DisplayServer=wayland

[Wayland]
SessionDir=/usr/share/wayland-sessions
EOF

systemctl set-default graphical.target
systemctl enable sddm

# Plasma renders through our open-source GBM backend; the proprietary one from
# nvidia-l4t-3d-core looks for a PCI GPU and aborts with "NVRM: No NVIDIA GPU
# found". install-gbm.sh already repointed the backend symlinks — assert it,
# because a desktop image that boots to a black screen is worse than one that
# fails loudly at build time.
if [[ ! -e /usr/lib/aarch64-linux-gnu/gbm/tegra_gbm.so ]]; then
	echo "!!! tegra_gbm.so missing — Plasma would start without a working GBM"
	echo "!!! backend. Check that install-gbm.sh ran before this script."
	exit 1
fi

echo "=== Xavier: KDE Plasma installed (Wayland, sddm)"
