#!/bin/sh
# Pin Xavier EMC clock to max rate.
#
# Workaround: /sys/kernel/nvpmodel_emc_cap/emc_iso_cap is created by the L4T
# downstream OOT kernel module which is not ported to upstream linux-yocto 6.18.
# Without that node, jetson_clocks skips EMC entirely and the memory controller
# stays at its conservative boot fallback (1600 MHz on Xavier) instead of max
# (2133 MHz). Direct write to bpmp/clk/emc/rate works on T194 BPMP firmware
# (tested 2026-04-21).
set -e
EMC=/sys/kernel/debug/bpmp/debug/clk/emc
[ -d "$EMC" ] || { echo "pin-emc-max: $EMC not present, nothing to do"; exit 0; }
MAX=$(cat "$EMC/max_rate")
# Lock the override FIRST: without mrq_rate_locked=1 the rate write is a
# one-shot request and BPMP is free to re-scale EMC back down as soon as any
# DVFS client asks — which is exactly when the NIC/GPU are under load. This
# mirrors what jetson_clocks writes via EMC_FREQ_OVERRIDE. The Yocto notes
# record that BPMP may ignore the lock write when no ICC client is active,
# so treat lock failure as non-fatal but say so.
if ! echo 1 > "$EMC/mrq_rate_locked" 2>/dev/null; then
    echo "pin-emc-max: WARNING: could not set mrq_rate_locked=1 — EMC pin may not survive DVFS requests" >&2
fi
echo "$MAX" > "$EMC/rate"
CUR=$(cat "$EMC/rate")
if [ "$CUR" != "$MAX" ]; then
    echo "pin-emc-max: ERROR: wrote ${MAX} Hz but EMC reports ${CUR} Hz — pin did not take" >&2
    exit 1
fi
echo "pin-emc-max: EMC pinned to ${MAX} Hz (mrq_rate_locked=$(cat "$EMC/mrq_rate_locked" 2>/dev/null || echo '?'))"
