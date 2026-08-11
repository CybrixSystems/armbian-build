#!/bin/bash
# Add tegra194 (Xavier) support back to jetson_clocks.
#
# L4T 36.4.4 dropped tegra194 entirely; every sysfs path below is taken from
# the L4T 35.6.2 version of the same script. Ported verbatim from the Yocto
# recipe tegra-tools_36.4.4.bb (do_install:append:tegra194).
#
# The systemd/SysVinit fallback seds from the Yocto recipe are intentionally
# omitted: Armbian is systemd-only, so the upstream `systemctl` calls are fine.
set -euo pipefail

JC="${1:-/usr/bin/jetson_clocks}"
[[ -f "${JC}" ]] || { echo "jetson_clocks not found at ${JC}"; exit 0; }

if grep -q 'tegra194' "${JC}"; then
	echo "jetson_clocks already has tegra194 support — skipping"
	exit 0
fi

cp -a "${JC}" "${JC}.orig"

# 1. SOC detection
sed -i '/SOCFAMILY="tegra234"/a\	elif [[ "${CHIP}" =~ "tegra194" ]]; then\n\t\tSOCFAMILY="tegra194"' "${JC}"

# 2. host1x node
sed -i '/case "\${SOCFAMILY}" in/{
    N
    /HOST1X_NODE.*13e40000/i\		tegra194)\n\t\t\tHOST1X_NODE="/sys/devices/platform/13e10000.host1x"\n\t\t\t;;
}' "${JC}"

# 3. GPU TPCs — GV11B has 4
sed -i '/get_platform_gpu_tpcs/,/^}/{
    /tegra234)/i\		tegra194)\n\t\t\treturn 4\n\t\t\t;;
}' "${JC}"

# 4. EMC — tegra194 uses nvpmodel_emc_cap plus the bpmp debug clk tree.
# The nvpmodel daemon (and its emc_iso_cap node) does not exist on upstream
# kernels, and the old sed's "skip EMC" fallback meant jetson_clocks never
# wrote EMC_FREQ_OVERRIDE (mrq_rate_locked) — so EMC stayed unlocked and BPMP
# could re-scale it down under load, starving the NIC/GPU DMA. Fall back to
# BPMP max_rate as the cap source instead, exactly as the current Yocto
# tegra-tools_36.4.4.bb does (hardware-verified 2026-04-27).
sed -i '/^do_emc/,/^}/{
    /tegra234)/i\		tegra194)\n\t\t\tif [ -f "/sys/kernel/nvpmodel_emc_cap/emc_iso_cap" ]; then\n\t\t\t\tEMC_ISO_CAP="/sys/kernel/nvpmodel_emc_cap/emc_iso_cap"\n\t\t\telse\n\t\t\t\tEMC_ISO_CAP="/sys/kernel/debug/bpmp/debug/clk/emc/max_rate"\n\t\t\tfi\n\t\t\tEMC_MIN_FREQ="/sys/kernel/debug/bpmp/debug/clk/emc/min_rate"\n\t\t\tEMC_MAX_FREQ="/sys/kernel/debug/bpmp/debug/clk/emc/max_rate"\n\t\t\tEMC_CUR_FREQ="/sys/kernel/debug/bpmp/debug/clk/emc/rate"\n\t\t\tEMC_UPDATE_FREQ="/sys/kernel/debug/bpmp/debug/clk/emc/rate"\n\t\t\tEMC_FREQ_OVERRIDE="/sys/kernel/debug/bpmp/debug/clk/emc/mrq_rate_locked"\n\t\t\t;;
}' "${JC}"

# 5. DLA — same debug clk layout as tegra234
sed -i '/^do_dla/,/^}/{
    /tegra234)/{
        i\		tegra194)\n\t\t\tDLA0_CORE_MIN_FREQ="/sys/kernel/debug/clk/dla0_core/clk_min_rate"\n\t\t\tDLA0_CORE_MAX_FREQ="/sys/kernel/debug/clk/dla0_core/clk_max_rate"\n\t\t\tDLA0_CORE_CUR_FREQ="/sys/kernel/debug/clk/dla0_core/clk_rate"\n\t\t\tDLA0_FALCON_MIN_FREQ="/sys/kernel/debug/clk/dla0_falcon/clk_min_rate"\n\t\t\tDLA0_FALCON_MAX_FREQ="/sys/kernel/debug/clk/dla0_falcon/clk_max_rate"\n\t\t\tDLA0_FALCON_CUR_FREQ="/sys/kernel/debug/clk/dla0_falcon/clk_rate"\n\t\t\tDLA1_CORE_MIN_FREQ="/sys/kernel/debug/clk/dla1_core/clk_min_rate"\n\t\t\tDLA1_CORE_MAX_FREQ="/sys/kernel/debug/clk/dla1_core/clk_max_rate"\n\t\t\tDLA1_CORE_CUR_FREQ="/sys/kernel/debug/clk/dla1_core/clk_rate"\n\t\t\tDLA1_FALCON_MIN_FREQ="/sys/kernel/debug/clk/dla1_falcon/clk_min_rate"\n\t\t\tDLA1_FALCON_MAX_FREQ="/sys/kernel/debug/clk/dla1_falcon/clk_max_rate"\n\t\t\tDLA1_FALCON_CUR_FREQ="/sys/kernel/debug/clk/dla1_falcon/clk_rate"\n\t\t\t;;
    }
}' "${JC}"

# 6. PVA — tegra194 has 2 PVAs with 2 VPS each
sed -i '/^do_pva/,/^}/{
    /tegra234)/{
        i\		tegra194)\n\t\t\tPVA0_VPS0_MIN_FREQ="/sys/kernel/debug/clk/pva0_vps0/clk_min_rate"\n\t\t\tPVA0_VPS0_MAX_FREQ="/sys/kernel/debug/clk/pva0_vps0/clk_max_rate"\n\t\t\tPVA0_VPS0_CUR_FREQ="/sys/kernel/debug/clk/pva0_vps0/clk_rate"\n\t\t\tPVA0_VPS1_MIN_FREQ="/sys/kernel/debug/clk/pva0_vps1/clk_min_rate"\n\t\t\tPVA0_VPS1_MAX_FREQ="/sys/kernel/debug/clk/pva0_vps1/clk_max_rate"\n\t\t\tPVA0_VPS1_CUR_FREQ="/sys/kernel/debug/clk/pva0_vps1/clk_rate"\n\t\t\tPVA0_AXI_MIN_FREQ="/sys/kernel/debug/clk/pva0_axi/clk_min_rate"\n\t\t\tPVA0_AXI_MAX_FREQ="/sys/kernel/debug/clk/pva0_axi/clk_max_rate"\n\t\t\tPVA0_AXI_CUR_FREQ="/sys/kernel/debug/clk/pva0_axi/clk_rate"\n\t\t\tPVA1_VPS0_MIN_FREQ="/sys/kernel/debug/clk/pva1_vps0/clk_min_rate"\n\t\t\tPVA1_VPS0_MAX_FREQ="/sys/kernel/debug/clk/pva1_vps0/clk_max_rate"\n\t\t\tPVA1_VPS0_CUR_FREQ="/sys/kernel/debug/clk/pva1_vps0/clk_rate"\n\t\t\tPVA1_VPS1_MIN_FREQ="/sys/kernel/debug/clk/pva1_vps1/clk_min_rate"\n\t\t\tPVA1_VPS1_MAX_FREQ="/sys/kernel/debug/clk/pva1_vps1/clk_max_rate"\n\t\t\tPVA1_VPS1_CUR_FREQ="/sys/kernel/debug/clk/pva1_vps1/clk_rate"\n\t\t\tPVA1_AXI_MIN_FREQ="/sys/kernel/debug/clk/pva1_axi/clk_min_rate"\n\t\t\tPVA1_AXI_MAX_FREQ="/sys/kernel/debug/clk/pva1_axi/clk_max_rate"\n\t\t\tPVA1_AXI_CUR_FREQ="/sys/kernel/debug/clk/pva1_axi/clk_rate"\n\t\t\t;;
    }
}' "${JC}"

# 7. CVNAS — tegra194 only
sed -i '/^do_cvnas/,/^}/{
    /case "\${ACTION}" in/i\	case "${SOCFAMILY}" in\n\t\ttegra194)\n\t\t\tCVNAS_MIN_FREQ="/sys/kernel/debug/clk/cvnas/clk_min_rate"\n\t\t\tCVNAS_MAX_FREQ="/sys/kernel/debug/clk/cvnas/clk_max_rate"\n\t\t\tCVNAS_CUR_FREQ="/sys/kernel/debug/clk/cvnas/clk_rate"\n\t\t\t;;\n\tesac
}' "${JC}"

# 8. Tj thermal zone — JP5 behaviour for tegra194. JP6 added Tj logic for
# Orin; on the p2972 dev kit BPMP firmware reports num_zones=3 and sensor #7
# (Tj) never enumerates, so without guards jetson_clocks errors out of
# do_fan() with "Failed to find policy of Tj thermal zone!" before setting
# fan PWM. Gate every Tj-touching line on SOCFAMILY=tegra234 (ported from
# Yocto tegra-tools_36.4.4.bb seds 8a/8b/8c).
# 8a. TJ_ZONE assignment: only probe sysfs on tegra234.
sed -i 's#^\tTJ_ZONE="\$(grep -il tj /sys/class/thermal/thermal_zone\*/type | xargs dirname)"$#\tif [ "${SOCFAMILY}" = "tegra234" ]; then TJ_ZONE="$(grep -il tj /sys/class/thermal/thermal_zone*/type | xargs -r dirname)"; else TJ_ZONE=""; fi#' "${JC}"
# 8b. Early-exit guard: only error/return on tegra234 (where Tj is expected).
sed -i 's#^\tif \[ ! -e "\${TJ_ZONE}/policy" \]; then$#\tif [ "${SOCFAMILY}" = "tegra234" ] \&\& [ ! -e "${TJ_ZONE}/policy" ]; then#' "${JC}"
# 8c. user_space policy switch: skip if TJ_ZONE is empty (tegra194 case),
# keeping ret="$?" semantics for the follow-up check.
sed -i 's#^\(\t*\)echo "user_space" > "\${TJ_ZONE}/policy"$#\1if [ -n "${TJ_ZONE}" ]; then echo "user_space" > "${TJ_ZONE}/policy"; else true; fi#' "${JC}"

# 9. CPUIDLE warning → INFO. Upstream Tegra194 DT has no cpu-idle-states
# (WFI fallback); the warning suggests misconfiguration where there is none.
sed -i 's#echo "WARNING! CPUIDLE is not supported!"#echo "INFO: CPUIDLE disabled (no cpu-idle-states in upstream Tegra194 DT, WFI fallback in use)"#' "${JC}"

bash -n "${JC}" || { echo "!!! patched jetson_clocks fails syntax check, reverting"; mv "${JC}.orig" "${JC}"; exit 1; }
echo "jetson_clocks patched for tegra194"
