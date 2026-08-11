#!/bin/bash
# NVIDIA L4T userspace + CUDA 12.6 for Jetson AGX Xavier on Armbian.
# Runs inside the arm64 rootfs chroot.
#
# Version strategy, inherited from the working Yocto build:
#   - Driver userspace + CUDA come from L4T *36.4* (t234/common feeds). L4T 36.x
#     never shipped a t194 feed — Xavier is EOL there — but the T234 driver
#     userspace drives GV11B once the OOT nvgpu modules expose it.
#   - GPU firmware (gv11b netlists) and USB firmware (xusb) do NOT exist in
#     36.4 and are backported from L4T *35.6.2* (the last t194 release).
#   - CUDA stays at 12.6. TensorRT 8.6 is consumed via the DeepStream 7.0
#     container, not natively: native TRT 10.3 has no sm_72 SRAM config.
set -euo pipefail

# No terminal in the chroot: any debconf/dpkg prompt would abort on EOF.
export DEBIAN_FRONTEND=noninteractive

L4T_MAJOR="r36.4"
L4T_T194_FALLBACK="r35.6"

# ---------------------------------------------------------------------------
# Apt feeds
#
# NOTE: these debs are built for Ubuntu 22.04 (jammy). On Ubuntu 26.04
# (resolute) their Depends fields name jammy-era sonames (libssl3 rather than
# libssl3t64, python3.10). The libraries themselves are fine — glibc and the
# NVIDIA blobs are backward compatible — but apt's solver will refuse. We
# therefore download and repack rather than plain `apt-get install`.
# ---------------------------------------------------------------------------
apt-get install -y --no-install-recommends ca-certificates curl gnupg

# NVIDIA's Jetson feeds are signed with the jetson-ota-public key. Without it
# apt rejects the repos as unsigned, every `apt-get download` silently returns
# nothing, and the image builds successfully with ZERO NVIDIA packages.
KEYRING=/usr/share/keyrings/nvidia-l4t.gpg
curl -fsSL https://repo.download.nvidia.com/jetson/jetson-ota-public.asc \
	| gpg --dearmor -o "${KEYRING}"

install -d /etc/apt/sources.list.d
cat > /etc/apt/sources.list.d/nvidia-l4t.list <<EOF
deb [signed-by=${KEYRING}] https://repo.download.nvidia.com/jetson/common ${L4T_MAJOR} main
deb [signed-by=${KEYRING}] https://repo.download.nvidia.com/jetson/t234 ${L4T_MAJOR} main
EOF
cat > /etc/apt/sources.list.d/nvidia-l4t-t194-firmware.list <<EOF
deb [signed-by=${KEYRING}] https://repo.download.nvidia.com/jetson/t194 ${L4T_T194_FALLBACK} main
EOF

apt-get update

# Fail fast and loudly if the feeds did not come up — otherwise every
# download below no-ops and the resulting image looks fine but has no CUDA.
# NOTE: do not write this as `apt-cache policy ... | grep -q ...`. Under
# `set -o pipefail`, grep -q exits on the first match, apt-cache dies of
# SIGPIPE (141) and the pipeline reports failure even though the match
# succeeded — which made this gate fire on a perfectly good feed.
POLICY_OUT="$(apt-cache policy nvidia-l4t-core 2>&1 || true)"
if ! grep -q 'Candidate: [0-9]' <<< "${POLICY_OUT}"; then
	echo "!!! NVIDIA L4T feeds unusable — nvidia-l4t-core has no candidate version."
	echo "--- DIAGNOSTICS ---"
	echo "* dpkg architecture: $(dpkg --print-architecture)"
	echo "* foreign architectures: $(dpkg --print-foreign-architectures | tr '\n' ' ')"
	echo "* sources.list.d/nvidia-l4t.list:"
	cat /etc/apt/sources.list.d/nvidia-l4t.list
	echo "* apt-cache policy nvidia-l4t-core (raw):"
	apt-cache policy nvidia-l4t-core 2>&1 || true
	echo "* apt-cache madison nvidia-l4t-core:"
	apt-cache madison nvidia-l4t-core 2>&1 | head || true
	echo "* how many nvidia-l4t-* packages are visible at all:"
	apt-cache pkgnames nvidia-l4t 2>&1 | head -20 || true
	echo "* NVIDIA Packages lists actually on disk:"
	ls -la /var/lib/apt/lists/ 2>/dev/null | grep -i nvidia || echo "  (none)"
	echo "-------------------"
	echo "!!! Refusing to build an image that silently lacks the whole NVIDIA stack."
	exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
cd "${WORK}"

# ---------------------------------------------------------------------------
# repack_install <pkg...>
#
# Downloads each package and reinstalls it with Depends/Recommends stripped,
# so jammy-era dependency names do not block installation on resolute. The
# runtime dependencies that actually matter (libc, libstdc++, libdrm) are
# satisfied by the distro and installed separately below.
# ---------------------------------------------------------------------------
MISSING=()

repack_install() {
	local pkg
	for pkg in "$@"; do
		echo "--- repack: ${pkg}"
		rm -rf "${WORK}/x"
		apt-get download "${pkg}" 2>/dev/null || {
			# Recorded, not swallowed. A missing package here means the
			# image lacks part of the NVIDIA stack; the caller decides
			# whether that is fatal (see the MISSING check at the end).
			echo "!!! ${pkg} NOT available in the configured feeds"
			MISSING+=("${pkg}")
			continue
		}
		local deb
		deb=$(ls -1 "${pkg}"_*.deb | head -1)
		dpkg-deb -R "${deb}" "${WORK}/x"
		sed -i -e '/^Depends:/d' -e '/^Recommends:/d' -e '/^Pre-Depends:/d' \
			"${WORK}/x/DEBIAN/control"

		# L4T maintainer scripts gate on /proc/device-tree/compatible to
		# confirm they are running on Tegra hardware. In a cross-build
		# chroot there is no device tree, so preinst aborts and dpkg
		# refuses the package. Drop preinst; the checks it performs are
		# about the target board, which we already know.
		rm -f "${WORK}/x/DEBIAN/preinst"

		# Same guard appears in some postinst scripts. Neutralise just the
		# device-tree read rather than dropping postinst wholesale — those
		# scripts also create ld.so.conf entries and symlinks we want.
		if [[ -f "${WORK}/x/DEBIAN/postinst" ]]; then
			sed -i 's#\(.*\)/proc/device-tree/compatible#\1/dev/null#g' \
				"${WORK}/x/DEBIAN/postinst"
		fi
		dpkg-deb -b "${WORK}/x" "${WORK}/repacked-${pkg}.deb" > /dev/null
		# --force-conf*: some L4T packages ship conffiles that already exist
		# in the Ubuntu base (e.g. /etc/default/rng-tools). Without these,
		# dpkg opens an interactive prompt and dies on EOF in the chroot.
		dpkg -i --force-overwrite --force-confdef --force-confold \
			"${WORK}/repacked-${pkg}.deb"
		rm -f "${deb}"
	done
}

# Real distro-side dependencies of the NVIDIA blobs, installed the normal way.
apt-get install -y --no-install-recommends \
	libdrm2 libegl1 libgles2 libwayland-client0 libwayland-egl1 \
	libx11-6 libxext6 python3 pkg-config

# --- Driver userspace: libcuda.so, nvmap userspace, EGL/GLES vendor libs ---
# nvidia-l4t-gbm is installed for libnvidia-egl-gbm.so.1 (the EGL external
# platform, which we do want) and NOT for the GBM backend it also ships. Its
# libnvidia-allocator.so backend is PCI/NVRM-only and unusable on Tegra194;
# graphics/install-gbm.sh repoints the /usr/lib/*/gbm/*.so links at the
# open-source tegra-udrm-gbm afterwards.
repack_install \
	nvidia-l4t-core \
	nvidia-l4t-cuda \
	nvidia-l4t-3d-core \
	nvidia-l4t-gbm \
	nvidia-l4t-multimedia \
	nvidia-l4t-multimedia-utils \
	nvidia-l4t-gstreamer \
	nvidia-l4t-tools \
	nvidia-l4t-init \
	nvidia-l4t-firmware

# --- CUDA 12.6 toolkit ---
#
# Every transitive dependency has to be listed explicitly: repack_install
# strips the Depends field, so apt pulls nothing in on its own. Verified on
# hardware — without cuda-crt-12-6 and cuda-nvvm-12-6 the runtime works fine
# but nvcc dies with "crt/host_config.h: No such file or directory", which is
# easy to miss because CUDA programs still RUN, they just cannot be compiled
# on the device.
repack_install \
	cuda-cudart-12-6 \
	cuda-nvcc-12-6 \
	cuda-nvrtc-12-6 \
	cuda-cudart-dev-12-6 \
	cuda-crt-12-6 \
	cuda-nvvm-12-6 \
	libcublas-12-6 \
	libcufft-12-6 \
	libcurand-12-6 \
	libcusolver-12-6 \
	libcusparse-12-6 \
	cuda-toolkit-12-6

# --- GPU firmware (gv11b) ---
#
# The r36.4 package ships lib/firmware/nvidia/gv11b/ with SIX files — PMU and
# ACR blobs only. nvgpu needs FIFTEEN, and requests them as "gv11b/<file>",
# i.e. from /lib/firmware/gv11b/ WITHOUT the nvidia/ prefix. Missing from
# r36.4: the four netlists (NETA/NETB/NETC/NETD_img.bin) and the context
# switch microcode (fecs.bin, gpccs.bin + signatures).
#
# Symptom when this is wrong — the GPU never initialises, on hardware:
#   gk20a 17000000.gpu: Direct firmware load for gv11b/NETD_img.bin failed
#   nvgpu_netlist_init_ctx_vars_fw:710 [ERR] failed to load netlist image!!
#   nvgpu_finalize_poweron:1095 [ERR] Failed initialization for: ...
#
# Do NOT be fooled by /lib/firmware/nvidia/gv11b existing and looking
# populated: checking the directory rather than its contents is exactly how
# this was missed the first time round. Only the r35.6 (t194) build has the
# complete set, which is why meta-tegra backports it — that note was right.
echo "--- gv11b firmware from L4T ${L4T_T194_FALLBACK} (t194)"
rm -rf "${WORK}/gpufw"

GV11B_VER="$(apt-cache madison nvidia-l4t-firmware 2>/dev/null \
	| awk -F'|' '{gsub(/ /,"",$2); print $2}' | grep '^35\.6\.' | head -1)"

if [[ -z "${GV11B_VER}" ]]; then
	echo "!!! nvidia-l4t-firmware has no 35.6.x candidate in the t194 feed."
	echo "!!! Without it the GPU cannot initialise. Extract lib/firmware/gv11b/"
	echo "!!! from the Jetson_Linux_R35.6.x BSP tarball instead."
	exit 1
fi

echo "--- using nvidia-l4t-firmware=${GV11B_VER} for gv11b"
apt-get download "nvidia-l4t-firmware=${GV11B_VER}"
dpkg-deb -x nvidia-l4t-firmware_*.deb "${WORK}/gpufw"

# Only gv11b. Installing the whole 35.6 firmware set over the 36.4 one would
# mix generations for every other device on the SoC.
cp -a "${WORK}/gpufw/lib/firmware/gv11b" /lib/firmware/
rm -f nvidia-l4t-firmware_*.deb

# Assert on the files nvgpu actually opens, not on the directory.
for f in NETD_img.bin NETA_img.bin fecs.bin gpccs.bin; do
	if [[ ! -s "/lib/firmware/gv11b/${f}" ]]; then
		echo "!!! /lib/firmware/gv11b/${f} missing or empty."
		echo "!!! nvgpu will load but the GPU will never come out of reset."
		exit 1
	fi
done
echo "--- gv11b firmware: $(ls /lib/firmware/gv11b | wc -l) files (netlists + ctxsw ucode present)"

# xusb lives in its OWN package, nvidia-l4t-xusb-firmware — not in
# nvidia-l4t-firmware, where it is easy to go looking for it and conclude it
# does not exist. The r36.4 build of that package comes from the t234 pool and
# carries only xusb_t234_prod.bin; the tegra194 blob exists solely in the
# r35.6 (t194) build, hence the explicit version pin below: with both feeds
# enabled apt would otherwise resolve to the T234-only 36.x version.
echo "--- xusb firmware from L4T ${L4T_T194_FALLBACK} (t194)"
rm -rf "${WORK}/fw"

XUSB_VER="$(apt-cache madison nvidia-l4t-xusb-firmware 2>/dev/null \
	| awk -F'|' '{gsub(/ /,"",$2); print $2}' | grep '^35\.6\.' | head -1)"

if [[ -z "${XUSB_VER}" ]]; then
	echo "!!! nvidia-l4t-xusb-firmware has no 35.6.x candidate in the t194 feed."
	echo "!!! Xavier is EOL there; if NVIDIA retired the feed, extract"
	echo "!!! lib/firmware/nvidia/tegra194/xusb.bin from the Jetson_Linux_R35.6.2"
	echo "!!! BSP tarball instead."
	exit 1
fi

echo "--- using nvidia-l4t-xusb-firmware=${XUSB_VER}"
apt-get download "nvidia-l4t-xusb-firmware=${XUSB_VER}"
dpkg-deb -x nvidia-l4t-xusb-firmware_*.deb "${WORK}/fw"

# Only the tegra194 blob. The package also ships opt/ota_package/t23x/, which
# belongs to Orin and has no business in a Xavier image.
install -d /lib/firmware/nvidia/tegra194
install -m 0644 "${WORK}/fw/lib/firmware/nvidia/tegra194/xusb.bin" \
	/lib/firmware/nvidia/tegra194/xusb.bin

# Legacy path: some kernels request tegra19x_xusb_firmware directly rather
# than the nvidia/tegra194/ one. The upstream package ships this as a symlink.
ln -sfn nvidia/tegra194/xusb.bin /lib/firmware/tegra19x_xusb_firmware

rm -f nvidia-l4t-xusb-firmware_*.deb

if [[ ! -s /lib/firmware/nvidia/tegra194/xusb.bin ]]; then
	echo "!!! xusb.bin missing or empty after install — USB 3.0 would stay down."
	exit 1
fi
echo "--- xusb firmware installed ($(stat -c %s /lib/firmware/nvidia/tegra194/xusb.bin) bytes)"

# The t194 feed exists only for the blob above; leaving it enabled would let
# apt-get upgrade pull 35.x driver packages over the 36.4 set.
rm -f /etc/apt/sources.list.d/nvidia-l4t-t194-firmware.list

# --- jetson_clocks: upstream 36.4 build only knows tegra234 ---
if [[ -f /usr/bin/jetson_clocks ]]; then
	bash /tmp/overlay/xavier/l4t/patch-jetson-clocks.sh
fi

# --- Host compiler for nvcc ---
#
# Ubuntu 26.04 ships GCC 15; CUDA 12.6 accepts up to 13 and 12.9 up to 14.
# GCC 15 is not merely gated by a version check — libstdc++ 15's <type_traits>
# uses builtins (__is_pointer) that nvcc's EDG frontend does not know, so
# -allow-unsupported-compiler does not help either. Verified on hardware.
#
# g++-14 compiles CUDA 12.9 cleanly with no override flags; g++-13 is kept as
# the fallback for CUDA 12.6.
apt-get install -y --no-install-recommends gcc-14 g++-14 gcc-13 g++-13

# nvcc honours NVCC_CCBIN, so device builds work without passing -ccbin.
cat > /etc/profile.d/cuda-ccbin.sh <<'EOF'
# CUDA cannot use the system GCC 15 on this release; see fix-cuda-headers.sh.
export NVCC_CCBIN=g++-14
EOF
chmod 0644 /etc/profile.d/cuda-ccbin.sh

bash /tmp/overlay/xavier/l4t/fix-cuda-headers.sh

# --- ld.so + Docker ---
# Do NOT write /etc/ld.so.conf.d/nvidia-tegra.conf here: that filename belongs to
# nvidia-l4t-core, which ships it pointing at /usr/lib/aarch64-linux-gnu/nvidia —
# where L4T r36 actually puts libcuda, libnvbufsurface, libnvidia-egl-gbm and the
# rest. Overwriting it with the r35-era "tegra" path takes the whole driver
# userspace off the loader's search path. Use a separate file for the extra dirs.
cat > /etc/ld.so.conf.d/xavier-nvidia-extra.conf <<'EOF'
/usr/lib/aarch64-linux-gnu/tegra
/usr/lib/aarch64-linux-gnu/tegra-egl
EOF
if ! grep -rqs '/usr/lib/aarch64-linux-gnu/nvidia' /etc/ld.so.conf.d/; then
	echo "!!! nvidia-l4t-core did not install its ld.so.conf entry for"
	echo "!!! /usr/lib/aarch64-linux-gnu/nvidia — libcuda and friends will not be found."
	exit 1
fi
echo "/usr/local/cuda-12.6/lib64" > /etc/ld.so.conf.d/cuda-12-6.conf
ldconfig

apt-get install -y --no-install-recommends docker.io
repack_install nvidia-container-toolkit || true

apt-get clean
rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Report what did not make it in. Anything in CRITICAL missing means the image
# cannot do what this project exists to do, so fail the build rather than ship
# a plausible-looking image without CUDA.
# ---------------------------------------------------------------------------
if [[ ${#MISSING[@]} -gt 0 ]]; then
	echo "=== Packages that could not be installed: ${MISSING[*]}"
	CRITICAL="nvidia-l4t-core nvidia-l4t-cuda cuda-cudart-12-6 cuda-nvcc-12-6"
	for c in ${CRITICAL}; do
		for m in "${MISSING[@]}"; do
			if [[ "${c}" == "${m}" ]]; then
				echo "!!! CRITICAL package '${c}' missing — failing the build."
				exit 1
			fi
		done
	done
	echo "=== None of the missing packages are critical; continuing."
fi
