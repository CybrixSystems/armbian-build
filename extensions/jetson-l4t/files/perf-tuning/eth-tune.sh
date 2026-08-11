#!/bin/bash
# Xavier 1 GbE EQOS performance tuning. The active driver on mainline kernel
# 6.18 is stmmac (dwmac-dwc-qos-eth), which matches "nvidia,tegra186-eqos"
# from upstream tegra194.dtsi. The interface is named "end0" by default;
# legacy "eth0" is accepted for backward compatibility.
#
# The T194 EQOS DT declares a single IRQ and no MTL queue config, so stmmac
# runs ONE RX and ONE TX hardware queue. RPS/RFS below spreads the softirq
# half across all 8 Carmel cores; the hard IRQ half stays on one core by
# hardware design. XPS is intentionally NOT configured — with a single TX
# queue there is nothing to steer.
#
# This script is a mitigation, not the fix. The structural fixes live in the
# kernel DT patch (0008, AXI outstanding limits) and in pin-emc-max /
# jetson-clocks (EMC starvation at boot clocks).
#
# Run at boot via systemd (eth-tune.service, ordered after pin-emc-max).
set -euo pipefail

# Warn instead of dying, but NEVER silently: this repo has been burned by
# silent skips before. Every failed knob costs one journal line.
warn() { echo "eth-tune: WARNING: $*" >&2; }

IFACE="${1:-}"
# Detect-and-wait in one loop: a detect-then-wait split misses an end0 that
# appears after the first detection pass.
if [[ -z "${IFACE}" ]]; then
    for _ in $(seq 1 30); do
        for candidate in end0 eth0; do
            if [[ -d "/sys/class/net/${candidate}" ]]; then
                IFACE="${candidate}"
                break 2
            fi
        done
        sleep 1
    done
fi

if [[ -z "${IFACE}" || ! -d "/sys/class/net/${IFACE}" ]]; then
    # The EQOS NIC is soldered on the module; no interface after 30 s means
    # the driver failed to probe. That must be loud, not an exit 0.
    echo "eth-tune: ERROR: no end0/eth0 after 30s — stmmac did not probe EQOS" >&2
    exit 1
fi

echo "eth-tune: configuring ${IFACE} (driver: $(basename "$(readlink -f /sys/class/net/"${IFACE}"/device/driver 2>/dev/null || echo unknown)"))"

# RPS: spread RX softirq processing across all 8 Carmel cores (0xff).
# Essential for >500 Mbps on the single hardware RX queue.
for q in /sys/class/net/"${IFACE}"/queues/rx-*/rps_cpus; do
    if [[ -w "$q" ]]; then echo ff > "$q"; else warn "cannot write $q"; fi
done

# RFS: flow-affine RX to the CPU where the application socket lives.
echo 32768 > /proc/sys/net/core/rps_sock_flow_entries || warn "rps_sock_flow_entries not applied"
for q in /sys/class/net/"${IFACE}"/queues/rx-*/rps_flow_cnt; do
    if [[ -w "$q" ]]; then echo 4096 > "$q"; else warn "cannot write $q"; fi
done

# Net core socket buffers (kernel-wide, not per-iface).
echo 16777216 > /proc/sys/net/core/rmem_max || warn "rmem_max not applied"
echo 16777216 > /proc/sys/net/core/wmem_max || warn "wmem_max not applied"
echo 65536    > /proc/sys/net/core/netdev_max_backlog || warn "netdev_max_backlog not applied"

if command -v ethtool >/dev/null 2>&1; then
    # Interrupt coalescing: batch IRQs. Loud on failure — stmmac supports
    # both knobs, so an error here means something real changed.
    ethtool -C "${IFACE}" rx-usecs 16 tx-usecs 64 || warn "coalescing not applied"
    # stmmac DWMAC4 ring max is 1024 on T194 EQOS (verified on the Yocto
    # reference image 2026-04-27).
    ethtool -G "${IFACE}" rx 1024 tx 1024 || warn "ring resize not applied"
    ethtool -K "${IFACE}" rx on tx on tso on gso on gro on || warn "offloads not applied"
    # Baseline counters into the journal: with a "dies under load" history,
    # a boot-time snapshot makes post-mortem `ethtool -S` diffs meaningful.
    echo "eth-tune: baseline ethtool -S ${IFACE}:"
    ethtool -S "${IFACE}" | grep -Ei 'drop|err|overflow|fifo|reset' || true
else
    warn "ethtool not installed — coalescing/ring/offload tuning skipped"
fi

echo "eth-tune: ${IFACE} tuning applied"
