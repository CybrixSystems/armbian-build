#!/bin/bash
# nvidia-kernel-oot as a DKMS package for Armbian.
#
# Yocto builds these modules as a bitbake recipe against the staged kernel.
# Armbian has no out-of-tree mechanism, so the source lands in /usr/src and
# DKMS rebuilds it on every kernel upgrade — the one real maintenance win of
# Armbian over Yocto here.
#
# Source: OE4T/nvidia-kernel-oot, branch wip-r36.5-6.18 (r36.4.4 tree plus
# kernel 6.11+ compat), pinned to the same SRCREV the Yocto build uses so the
# module set shares the lineage of the known-good image.
#
# Strategy: build ONCE here, install the resulting modules directly, then
# derive dkms.conf from what was actually produced and register it for future
# kernels. The module list of this tree varies by version and kernel config,
# so hardcoding BUILT_MODULE_NAME entries would silently drop modules.
set -euo pipefail

PKG_NAME="nvidia-oot"
PKG_VERSION="36.5"
SRCREV="3428d01926de97ca8b0f25fe6edd9c76e19472a1"
SRCBRANCH="wip-r36.5-6.18"
SRC="/usr/src/${PKG_NAME}-${PKG_VERSION}"
PATCHES="/tmp/overlay/xavier/dkms"

apt-get install -y --no-install-recommends dkms git build-essential bc kmod

# The image's kernel. INSTALL_HEADERS=yes puts the matching headers in place.
KVER="$(ls -1 /lib/modules | head -1)"
KBUILD="/lib/modules/${KVER}/build"
echo "=== nvidia-oot DKMS for kernel ${KVER}"

if [[ ! -d "${KBUILD}" ]]; then
	echo "!!! No kernel headers at ${KBUILD} — cannot build OOT modules."
	echo "!!! INSTALL_HEADERS=yes is required for this board."
	exit 1
fi

rm -rf "${SRC}"
git clone --recurse-submodules -b "${SRCBRANCH}" \
	https://github.com/OE4T/nvidia-kernel-oot "${SRC}"
git -C "${SRC}" checkout "${SRCREV}"

# NEVER add --remote here. Each of the 8 submodules carries a `branch = ...`
# in .gitmodules (wip-r36.5-take-2 / l4t/l4t-r36.5); --remote would follow
# those branch tips instead of the gitlinks recorded in SRCREV and silently
# build a different tree than the reference Yocto image.
git -C "${SRC}" submodule update --init --recursive

# Confirm every submodule sits exactly on its SRCREV gitlink. `submodule
# status` prefixes '+' when the checkout differs and '-' when uninitialised;
# either means our source tree is not the one Yocto builds.
if git -C "${SRC}" submodule status --recursive | grep -q '^[+-]'; then
	echo "!!! submodule checkout does not match the gitlinks of ${SRCREV}"
	git -C "${SRC}" submodule status --recursive
	exit 1
fi

# The 15 Xavier patches. 0006 teaches mc-utils about tegra194 (nvgpu depends
# on it); 0007-0015 add T194 as an NVRM resource manager inside nvidia.ko;
# 0016 adds tegra194 to the host1x-fence device table.
for p in "${PATCHES}"/00*.patch; do
	echo "--- applying $(basename "${p}")"
	patch -p1 -d "${SRC}" < "${p}"
done

# ---------------------------------------------------------------------------
# Build. CC with -std=gnu17: the tree predates GCC 14's default of gnu23 and
# fails on old-style declarations otherwise — the same flag the Yocto recipe
# passes via EXTRA_OEMAKE.
# ---------------------------------------------------------------------------
# KERNEL_SRC and KBUILD_OUTPUT are NOT decorative: the tree's `conftest`
# target passes them on as NV_KERNEL_SOURCES / NV_KERNEL_OUTPUT, and NVIDIA's
# conftest probes the kernel headers through them to emit the NV_*_PRESENT
# macros. Leave them unset and conftest silently detects nothing, so the
# sources fall back to pre-5.18 code paths and the build dies on the long-gone
# <linux/dma-buf-map.h>. Under Yocto these come from OE's module.bbclass for
# free, which is why the same tree builds there and not here.
MAKE_ARGS=(
	KERNEL_PATH="${KBUILD}"
	KERNEL_HEADERS="${KBUILD}"
	KERNEL_OUTPUT="${KBUILD}"
	KERNEL_SRC="${KBUILD}"
	KBUILD_OUTPUT="${KBUILD}"
	IGNORE_PREEMPT_RT_PRESENCE=1
	IGNORE_CC_MISMATCH=1
	CC="gcc -std=gnu17"
)

echo "=== building nvidia-oot modules (slow under qemu emulation)"
if ! make -C "${SRC}" modules "${MAKE_ARGS[@]}" -j"$(nproc)"; then
	echo "!!! nvidia-oot build FAILED against kernel ${KVER}."
	echo "!!! This is the least-certain part of the Armbian port: the OOT tree"
	echo "!!! targets 6.18.22 (Yocto) and Armbian ships ${KVER}."
	exit 1
fi

# Install now, so the image has working modules without waiting for a
# first-boot DKMS run.
make -C "${SRC}" modules_install MODLIB="/lib/modules/${KVER}" "${MAKE_ARGS[@]}"
depmod -a "${KVER}"

# ---------------------------------------------------------------------------
# Derive dkms.conf from what the build actually produced, so kernel upgrades
# rebuild the same set.
# ---------------------------------------------------------------------------
mapfile -t KOS < <(cd "${SRC}" && find . -name '*.ko' -printf '%P\n' | sort)
if [[ ${#KOS[@]} -eq 0 ]]; then
	echo "!!! build reported success but produced no .ko files — refusing to continue."
	exit 1
fi
echo "=== built ${#KOS[@]} modules"

{
	echo "PACKAGE_NAME=\"${PKG_NAME}\""
	echo "PACKAGE_VERSION=\"${PKG_VERSION}\""
	echo "AUTOINSTALL=\"yes\""
	# Same KERNEL_SRC / KBUILD_OUTPUT requirement as the build above — without
	# them conftest emits no macros and the rebuild fails on kernel upgrade.
	echo "MAKE[0]=\"make modules KERNEL_PATH=\\\${kernel_source_dir} KERNEL_HEADERS=\\\${kernel_source_dir} KERNEL_OUTPUT=\\\${kernel_source_dir} KERNEL_SRC=\\\${kernel_source_dir} KBUILD_OUTPUT=\\\${kernel_source_dir} IGNORE_PREEMPT_RT_PRESENCE=1 IGNORE_CC_MISMATCH=1 CC='gcc -std=gnu17'\""
	echo "CLEAN=\"make clean KERNEL_PATH=\\\${kernel_source_dir} KERNEL_SRC=\\\${kernel_source_dir} KBUILD_OUTPUT=\\\${kernel_source_dir}\""
	i=0
	for ko in "${KOS[@]}"; do
		echo "BUILT_MODULE_NAME[${i}]=\"$(basename "${ko}" .ko)\""
		echo "BUILT_MODULE_LOCATION[${i}]=\"$(dirname "${ko}")\""
		echo "DEST_MODULE_LOCATION[${i}]=\"/updates\""
		i=$((i + 1))
	done
} > "${SRC}/dkms.conf"

dkms add -m "${PKG_NAME}" -v "${PKG_VERSION}" || true
echo "=== registered with DKMS; kernel upgrades will rebuild ${#KOS[@]} modules"

# nvmap must be present before nvgpu; nvidia is the NVRM resource manager.
# Autoload list mirrors KERNEL_MODULE_AUTOLOAD from the Yocto machine config
# (tegra194.inc). phy-tegra194-p2u is already in MODULES_INITRD for NVMe root.
cat > /etc/modules-load.d/xavier-nvidia-oot.conf <<'EOF'
nvmap
nvidia
nvgpu
tegra-bpmp-thermal
ina3221
xhci-tegra
EOF
