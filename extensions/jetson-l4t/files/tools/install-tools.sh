#!/bin/bash
# Diagnostic and verification tools for the Xavier image.
#
# These are the tools docs/FLASHING.md's post-boot checklist actually invokes.
# Without them the checklist cannot be run on the device, which is the one
# moment where having them matters most — a freshly flashed board with no
# network configured yet cannot just apt-get them.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "=== Xavier: diagnostic tools"

# install-gbm.sh wipes /var/lib/apt/lists at the end, so by the time we get
# here apt has no index and reports perfectly ordinary packages (nvme-cli,
# tcpdump, sysstat) as "Unable to locate".
apt-get update

apt-get install -y --no-install-recommends \
	ethtool iperf3 \
	pciutils usbutils nvme-cli i2c-tools \
	lm-sensors smartmontools \
	htop iotop sysstat \
	tcpdump iproute2 \
	pv rsync \
	device-tree-compiler \
	libdrm-tests

# libdrm-tests carries modetest, which is how you confirm the DRM driver name
# the GBM backend is looked up by ("tegra") — see NOTES/03-grafika-gbm-wayland.md.
if ! command -v modetest > /dev/null 2>&1; then
	echo "!!! modetest not present despite libdrm-tests — GBM backend name cannot"
	echo "!!! be confirmed on-device without it."
fi

echo "=== Xavier: diagnostic tools installed"
