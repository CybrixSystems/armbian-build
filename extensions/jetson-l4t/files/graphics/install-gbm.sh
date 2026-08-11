#!/bin/bash
# Open-source GBM backend (tegra-udrm-gbm) + NVIDIA egl-gbm external platform.
# Runs inside the arm64 rootfs chroot, after install-l4t.sh and install-dkms.sh.
#
# WHY THIS EXISTS
# ---------------
# The proprietary GBM backend shipped in nvidia-l4t-gbm is libnvidia-allocator.so,
# which reaches the GPU through NVRM. NVRM enumerates GPUs on the PCI bus only.
# On Tegra194 the GV11B is an on-SoC device behind host1x/nvgpu, never on PCI, so
# every gbm_create_device() ends in "NVRM: No NVIDIA GPU found" — no EGL, hence no
# Wayland compositor at all. Yocto/meta-tegra solves this with
# PREFERRED_RPROVIDER_tegra-gbm-backend = "tegra-udrm-gbm": an MIT-licensed backend
# that allocates through NvBufSurface (nvmap) and DRM dumb buffers instead. This
# script is the Armbian equivalent of that recipe.
#
# HOW GBM FINDS THE BACKEND
# -------------------------
# mesa's libgbm dlopen()s "<drm-driver-name>_gbm.so" from its compiled-in backend
# directory (/usr/lib/aarch64-linux-gnu/gbm on Debian/Ubuntu; GBM_BACKENDS_PATH
# overrides it), falling back to its own dri_gbm.so. The driver name comes from
# drmGetVersion() on the opened DRM fd. The display driver on Xavier is
# tegra-drm.ko, whose DRM name is "tegra" — so tegra_gbm.so is the link that
# actually gets loaded (meta-tegra commit 86f54b1d added exactly this). The
# tegra-udrm_gbm.so / nvidia-drm_gbm.so names are kept for parity with the
# proprietary package's link set.
#
# ABOUT "tegra-udrm"
# ------------------
# The name is historical. tegra_udrm.c was a userspace-DRM shim in the L4T 32.x /
# 35.x kernel trees. It does NOT exist in the r36.5 out-of-tree sources we build
# (OE4T/linux-nv-oot wip-r36.5-take-2 contains zero references to "udrm"; the only
# DRM module it produces is tegra-drm.ko). So install-dkms.sh does not and cannot
# produce tegra-udrm.ko, the Yocto machine config's KERNEL_MODULE_AUTOLOAD entry
# and `options tegra-udrm modeset=1` are inert there too, and the backend library
# keeps the name only because that is what upstream calls it.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

TRIPLET="aarch64-linux-gnu"
NV_LIBDIR="/usr/lib/${TRIPLET}/nvidia"
GBM_BACKENDS_DIR="/usr/lib/${TRIPLET}/gbm"
PATCHES="/tmp/overlay/xavier/graphics"

# Pinned to the exact revisions the reference Yocto build uses, so the Armbian
# image runs the same code as the known-good one.
TUDRM_GBM_SRCREV="13969b866134073936f10b0905f8b6e15c9b9e57"   # v1.1.0
EGL_GBM_SRCREV="39932b2cc4f44cdadd553cc931f3bebd4e348d10"     # v1.1.0
EGLEXTPLATFORM_SRCREV="7c8f8e2218e46b1a4aa9538520919747f1184d86" # v1.1

echo "=== Xavier: open-source GBM backend (tegra-udrm-gbm)"

# ---------------------------------------------------------------------------
# Preconditions. Each of these is something install-l4t.sh was supposed to have
# put in place; without them the build below would either fail with a confusing
# linker error or, worse, succeed against the wrong library.
# ---------------------------------------------------------------------------
if [[ ! -f "${NV_LIBDIR}/libnvbufsurface.so" ]]; then
	echo "!!! ${NV_LIBDIR}/libnvbufsurface.so missing."
	echo "!!! tegra-udrm-gbm allocates every buffer through NvBufSurface; it cannot"
	echo "!!! be built or run without it. Expected from nvidia-l4t-multimedia-utils."
	exit 1
fi

if [[ ! -f "${NV_LIBDIR}/libnvidia-egl-gbm.so.1" ]]; then
	echo "!!! ${NV_LIBDIR}/libnvidia-egl-gbm.so.1 missing — expected from nvidia-l4t-gbm."
	echo "!!! Without the EGL external platform, EGL cannot consume a gbm_device at"
	echo "!!! all and no Wayland compositor will start regardless of the GBM backend."
	exit 1
fi

# ---------------------------------------------------------------------------
# Build dependencies. The apt lists were wiped at the end of install-l4t.sh.
# ---------------------------------------------------------------------------
apt-get update
apt-get install -y --no-install-recommends \
	build-essential git meson ninja-build pkg-config patch kmod \
	libdrm-dev libgbm-dev libegl-dev ca-certificates

# libegl-dev is NOT in either project's meson.build dependency list — both
# assume EGL/egl.h is simply present, as it is on any distro with a GL stack.
# eglexternalplatform ships only its own interface headers, so without
# libegl-dev the egl-gbm build dies on "EGL/egl.h: No such file or directory".

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT

# ---------------------------------------------------------------------------
# nvbufsurface.h. Only the header is needed, and it lives in a 75 MB package
# whose real payload is sample code — so unpack it and take the two headers
# rather than installing it into the image.
# ---------------------------------------------------------------------------
echo "--- extracting NvBufSurface headers"
cd "${WORK}"
if ! apt-get download nvidia-l4t-jetson-multimedia-api; then
	echo "!!! could not download nvidia-l4t-jetson-multimedia-api (nvbufsurface.h)."
	exit 1
fi
dpkg-deb -x nvidia-l4t-jetson-multimedia-api_*.deb "${WORK}/mmapi"
MMAPI_INC="${WORK}/mmapi/usr/src/jetson_multimedia_api/include"
install -m 0644 "${MMAPI_INC}/nvbufsurface.h" "${MMAPI_INC}/nvbufsurftransform.h" \
	/usr/include/
rm -f nvidia-l4t-jetson-multimedia-api_*.deb

# ---------------------------------------------------------------------------
# eglexternalplatform: header-only interface egl-gbm builds against. Not
# packaged by Ubuntu, and it has no build step of its own — headers plus a .pc.
# ---------------------------------------------------------------------------
echo "--- eglexternalplatform ${EGLEXTPLATFORM_SRCREV:0:8}"
git clone -q https://github.com/NVIDIA/eglexternalplatform.git "${WORK}/eglext"
git -C "${WORK}/eglext" checkout -q "${EGLEXTPLATFORM_SRCREV}"
# /usr/include/EGL, not /usr/include: the shipped .pc hardcodes
# includedir=/usr/include/EGL. (meta-tegra's recipe installs to ${includedir}
# instead and gets away with it because OE stages headers differently.)
install -d /usr/include/EGL
install -m 0644 "${WORK}"/eglext/interface/*.h /usr/include/EGL/
install -d /usr/share/pkgconfig
install -m 0644 "${WORK}/eglext/eglexternalplatform.pc" /usr/share/pkgconfig/

# ---------------------------------------------------------------------------
# egl-gbm — NVIDIA's EGL-on-GBM external platform (libnvidia-egl-gbm.so.1).
#
# nvidia-l4t-gbm already ships a prebuilt 1.1.0 of this. We rebuild the same
# revision from source purely to carry the FindGbmDevice patch: upstream fails
# display initialisation when the KMS device is not itself an EGL renderer,
# which is exactly the Xavier topology (tegra-drm scans out, nvgpu renders).
# Installing with --libdir pointed at the nvidia/ directory overwrites the deb's
# copy in place, so there is never a question of which one the loader picks.
# ---------------------------------------------------------------------------
echo "--- egl-gbm ${EGL_GBM_SRCREV:0:8} (patched)"
git clone -q https://github.com/NVIDIA/egl-gbm.git "${WORK}/egl-gbm"
git -C "${WORK}/egl-gbm" checkout -q "${EGL_GBM_SRCREV}"
patch -p1 -d "${WORK}/egl-gbm" < "${PATCHES}/0001-egl-gbm-handle-kms-display-only-devices.patch"

# egl-gbm hardcodes -Werror via add_project_arguments. It was written for GCC 9
# and Armbian's toolchain is much newer, so an unrelated new warning would turn
# into a build failure. c_args lands after the project args and disarms it.
meson setup "${WORK}/egl-gbm/build" "${WORK}/egl-gbm" \
	--prefix=/usr \
	--libdir="lib/${TRIPLET}/nvidia" \
	--buildtype=release \
	-Dc_args=-Wno-error
ninja -C "${WORK}/egl-gbm/build"
ninja -C "${WORK}/egl-gbm/build" install

# The external-platform loader inside libEGL scans this directory. nvidia-l4t-gbm
# ships the file already; write it unconditionally so the path does not depend on
# that package's internals.
install -d /usr/share/egl/egl_external_platform.d
cat > /usr/share/egl/egl_external_platform.d/15_nvidia_gbm.json <<'EOF'
{
    "file_format_version" : "1.0.0",
    "ICD" : {
        "library_path" : "libnvidia-egl-gbm.so.1"
    }
}
EOF

# ---------------------------------------------------------------------------
# tegra-udrm-gbm — the GBM backend itself.
# ---------------------------------------------------------------------------
echo "--- tegra-udrm-gbm ${TUDRM_GBM_SRCREV:0:8} (patched)"
git clone -q https://github.com/oe4t/tegra-udrm-gbm.git "${WORK}/tegra-udrm-gbm"
git -C "${WORK}/tegra-udrm-gbm" checkout -q "${TUDRM_GBM_SRCREV}"
patch -p1 -d "${WORK}/tegra-udrm-gbm" \
	< "${PATCHES}/0001-tegra-udrm-gbm-dumb-buffer-fixes.patch"

# meson resolves nvbufsurface with cc.find_library(), which searches only the
# default linker paths. The L4T blobs live in a private directory that is on
# ld.so's search path but not on the linker's, hence the explicit -L.
LDFLAGS="-L${NV_LIBDIR}" meson setup "${WORK}/tegra-udrm-gbm/build" "${WORK}/tegra-udrm-gbm" \
	--prefix=/usr \
	--libdir="lib/${TRIPLET}" \
	--buildtype=release \
	-Dgbm-backends-path="${GBM_BACKENDS_DIR}"
ninja -C "${WORK}/tegra-udrm-gbm/build"
ninja -C "${WORK}/tegra-udrm-gbm/build" install

if [[ ! -f "${GBM_BACKENDS_DIR}/tegra-udrm_gbm.so" ]]; then
	echo "!!! meson reported success but ${GBM_BACKENDS_DIR}/tegra-udrm_gbm.so is absent."
	exit 1
fi

# ---------------------------------------------------------------------------
# Backend name links. These replace the ones nvidia-l4t-gbm points at
# libnvidia-allocator.so — the whole point of the exercise.
#
# "tegra" is the DRM driver name reported by tegra-drm.ko and is therefore the
# name libgbm will actually dlopen. The other two cost nothing and cover the
# proprietary package's naming.
# ---------------------------------------------------------------------------
ln -sf tegra-udrm_gbm.so "${GBM_BACKENDS_DIR}/tegra_gbm.so"
ln -sf tegra-udrm_gbm.so "${GBM_BACKENDS_DIR}/nvidia-drm_gbm.so"

ldconfig

# ---------------------------------------------------------------------------
# Display driver autoload.
#
# tegra-drm.ko is out-of-tree (built by install-dkms.sh) and binds by DT
# compatible, so it normally autoloads. Listing it explicitly means a missing or
# mis-probed module shows up as a systemd-modules-load failure in the journal
# rather than as a compositor that silently finds no /dev/dri/card0.
# ---------------------------------------------------------------------------
cat > /etc/modules-load.d/xavier-display.conf <<'EOF'
tegra-drm
EOF

# The Yocto machine config carries `options tegra-udrm modeset=1`. Only write it
# if such a module actually exists in this image — see the tegra-udrm note at the
# top of this file. A modprobe options stanza for a nonexistent module is silently
# ignored, which is exactly the kind of thing that later reads as "configured".
KVER="$(ls -1 /lib/modules | head -1)"
if modinfo -k "${KVER}" tegra-udrm > /dev/null 2>&1; then
	echo 'options tegra-udrm modeset=1' > /etc/modprobe.d/xavier-tegra-udrm.conf
	echo 'tegra-udrm' >> /etc/modules-load.d/xavier-display.conf
	echo "--- tegra-udrm module present; modeset=1 configured"
else
	echo "--- tegra-udrm module not built (expected on r36.5) — skipping its modprobe options"
fi

# ---------------------------------------------------------------------------
# Sanity check: the backend must not have unresolved shared-library references.
# A backend that fails to dlopen is indistinguishable at runtime from having no
# backend at all — libgbm silently falls back to dri_gbm.so, which cannot drive
# this hardware.
# ---------------------------------------------------------------------------
MISSING_LIBS="$(ldd "${GBM_BACKENDS_DIR}/tegra-udrm_gbm.so" | grep 'not found' || true)"
if [[ -n "${MISSING_LIBS}" ]]; then
	echo "!!! tegra-udrm_gbm.so has unresolved dependencies:"
	echo "${MISSING_LIBS}"
	exit 1
fi

echo "--- gbm backends:"
ls -l "${GBM_BACKENDS_DIR}"

apt-get clean
rm -rf /var/lib/apt/lists/*

echo "=== Xavier GBM path installed"
