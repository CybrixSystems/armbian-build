#!/bin/bash
# On-device installer for the NVIDIA L4T stack. Driven by
# jetson-l4t-firstboot.service on the first boot of a fresh image.
#
# The individual steps are the same scripts the build-time customize-image.sh
# used to run inside the chroot; the difference is only where they run. On the
# device they have an easier job: NVIDIA's debs check
# /proc/device-tree/compatible and install without the workarounds the chroot
# needed.
#
# Deliberately NOT idempotent-by-retry: a failed run leaves no stamp file, so
# the unit runs again on the next boot. Re-running a partially completed
# install is safe because every step is apt- or DKMS-driven.
set -euo pipefail

HERE=/usr/lib/jetson-l4t
STAMP_DIR=/var/lib/jetson-l4t
LOG=/var/log/jetson-l4t-install.log

exec > >(tee -a "${LOG}") 2>&1
echo "=== jetson-l4t first-boot install: $(date -Is) ==="

# Refuse on non-Tegra hardware rather than adding NVIDIA's Jetson feeds to an
# unrelated machine. The image should never reach one, but an unconditional
# `apt-get install` here would be a nasty way to find out otherwise.
COMPAT=/proc/device-tree/compatible
if ! tr '\0' '\n' < "${COMPAT}" 2>/dev/null | grep -q '^nvidia,'; then
	echo "Not an NVIDIA Tegra board according to ${COMPAT} — refusing to install L4T."
	exit 1
fi

# Headers for the running kernel: DKMS builds nvidia-oot against them. Without
# this the module build fails with a confusing "kernel source not found".
if [[ ! -d "/lib/modules/$(uname -r)/build" ]]; then
	echo "!!! No kernel headers for $(uname -r) — install linux-headers first."
	echo "    (The extension sets INSTALL_HEADERS=yes; a manual kernel swap can undo it.)"
	exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "--- 1/5 L4T userspace + CUDA ---"
bash "${HERE}/l4t/install-l4t.sh"

echo "--- 2/5 out-of-tree kernel modules (DKMS) ---"
bash "${HERE}/dkms/install-dkms.sh"

echo "--- 3/5 graphics (GBM backend, EGL external platform) ---"
bash "${HERE}/graphics/install-gbm.sh"

echo "--- 4/5 performance tuning (EMC floor, NIC, fan curve) ---"
for unit in pin-emc-max eth-tune fan-curve; do
	install -m 755 "${HERE}/perf-tuning/${unit}.sh" "/usr/local/sbin/${unit}.sh"
	install -m 644 "${HERE}/perf-tuning/${unit}.service" "/etc/systemd/system/${unit}.service"
	systemctl enable "${unit}.service"
done
install -m 644 "${HERE}/perf-tuning/jetson-clocks.service" /etc/systemd/system/
install -m 644 "${HERE}/modprobe/denylist-nvidia-pci.conf" /etc/modprobe.d/

echo "--- 5/5 finishing ---"
systemctl daemon-reload
update-initramfs -u -k "$(uname -r)"

mkdir -p "${STAMP_DIR}"
date -Is > "${STAMP_DIR}/.installed"

echo "=== done. Reboot to load the NVIDIA stack. ==="
echo "    Verify with: nvidia-smi is NOT available on Tegra — use"
echo "    'cat /proc/device-tree/compatible', 'lsmod | grep nvgpu' and a CUDA sample."
