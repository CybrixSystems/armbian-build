#!/usr/bin/env bash
#
# jetson-l4t: first-boot installer for the NVIDIA L4T stack on Jetson boards.
#
# WHAT THIS EXTENSION DOES *NOT* DO: it does not put a single byte of NVIDIA
# software into the image. Redistributing L4T userspace (libcuda, the GV11B
# firmware, the CUDA runtime) is not permitted under the NVIDIA SLA, so an
# image carrying it could not be published by Armbian at all.
#
# Instead the image ships only our own scripts plus a first-boot systemd unit.
# On the device — where the licence permits installation and where NVIDIA's
# own debs agree to install, because they check /proc/device-tree/compatible
# and refuse to unpack anywhere else — the unit adds NVIDIA's apt feeds,
# pulls the userspace, and builds the out-of-tree kernel modules through DKMS.
#
# The result: a redistributable image, and a device that reaches the same
# state a build-time installation would have produced, without Armbian ever
# hosting NVIDIA bits.
#
# Enable with:
#   ./compile.sh BOARD=jetson-agx-xavier ENABLE_EXTENSIONS=jetson-l4t ...
#
# Opting out is the default: without this extension the board builds as a
# plain mainline image (display via drm/tegra, software rendering, no CUDA),
# which is the configuration the opensource branch produces. Mainline has no
# driver for GV11B — see README.md.

function extension_prepare_config__jetson_l4t() {
	# The stack is Tegra-specific; refuse early and loudly rather than
	# producing an image whose first boot fails on an unrelated board.
	if [[ "${BOARD}" != jetson-* ]]; then
		exit_with_error "Extension jetson-l4t only applies to Jetson boards, got BOARD=${BOARD}"
	fi

	# nvidia-oot rebuilds against the running kernel's headers on the device.
	# Without them DKMS has nothing to build against and first boot aborts.
	declare -g INSTALL_HEADERS="yes"

	# dkms and the toolchain must be present before the network unit runs,
	# so they are installed into the image rather than fetched at runtime.
	declare -g PACKAGE_LIST_BOARD="${PACKAGE_LIST_BOARD} dkms build-essential bc ca-certificates curl gnupg"

	display_alert "Extension: ${EXTENSION}" "L4T stack will be installed on first boot, not baked into the image" "info"
}

function post_family_tweaks__jetson_l4t_install_firstboot() {
	display_alert "Extension: ${EXTENSION}: ${BOARD}" "installing first-boot L4T installer" "info"

	# Payload: our installer scripts and OOT patches. All of it is our own
	# work or patches against MIT/GPL sources — nothing redistributable-
	# restricted. See LICENSING notes in the payload directory.
	install -d "${SDCARD}/usr/lib/jetson-l4t"
	cp -r "${EXTENSION_DIR}/files/." "${SDCARD}/usr/lib/jetson-l4t/"
	chmod -R a+rX "${SDCARD}/usr/lib/jetson-l4t"
	find "${SDCARD}/usr/lib/jetson-l4t" -name '*.sh' -exec chmod +x {} +

	install -m 755 "${EXTENSION_DIR}/files/jetson-l4t-install.sh" \
		"${SDCARD}/usr/lib/jetson-l4t/jetson-l4t-install.sh"
	install -m 644 "${EXTENSION_DIR}/files/jetson-l4t-firstboot.service" \
		"${SDCARD}/etc/systemd/system/jetson-l4t-firstboot.service"

	# Belt and braces: on Tegra194 nouveau cannot bind GV11B anyway — its
	# platform match table ends at nvidia,gp10b (Tegra186) — so this is not
	# load-bearing today. It is kept because the same extension is meant to
	# cover Tegra186 boards, where nouveau *does* match gp10b and would race
	# the OOT stack for the GPU.
	cat <<- 'EOF' > "${SDCARD}/etc/modprobe.d/jetson-l4t-nouveau.conf"
		# Tegra GPUs are driven by the OOT NVIDIA stack installed by
		# jetson-l4t-firstboot.service, not by nouveau.
		blacklist nouveau
	EOF

	# extensions/nvidia.sh targets discrete PCI NVIDIA GPUs. It blacklists the
	# module literally named "nvidia" when lspci reports no [10de:] device —
	# and on Tegra the GPU is on-SoC, never on the PCI bus, so that check
	# always fails and it would disable exactly our NVRM module.
	rm -f "${SDCARD}/etc/modprobe.d/armbian-nvidia-disabled.conf"

	chroot_sdcard systemctl --no-reload enable jetson-l4t-firstboot.service

	return 0
}
