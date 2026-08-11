# jetson-l4t

Installs the NVIDIA L4T stack (CUDA userspace, out-of-tree kernel modules,
GBM/EGL graphics) on Jetson boards **at first boot**, not at image build time.

```bash
./compile.sh BOARD=jetson-agx-xavier BRANCH=current RELEASE=resolute \
             ENABLE_EXTENSIONS=jetson-l4t
```

Without the extension the same board builds a plain mainline image:
display through `drm/tegra`, no GPU acceleration, no CUDA, everything
redistributable.

Note that "no GPU acceleration" is not a choice we are making — mainline has
no driver for Tegra194's GV11B at all. `tegra194.dtsi` declares
`gpu@17000000` with `compatible = "nvidia,gv11b"`, and nothing binds it:
nouveau's platform match table stops at `nvidia,gp10b` (Tegra186), and
nova-core targets GSP-based discrete GPUs, which Volta iGPU is not. So the
choice on Tegra194 is this extension or software rendering.

## Why first boot, and not the image

Three independent reasons, in decreasing order of how much they constrain us:

1. **Licensing.** L4T userspace — `libcuda`, the GV11B firmware, the CUDA
   runtime — is covered by the NVIDIA SLA and may not be redistributed. An
   image containing it is not something Armbian can publish. This alone
   settles the question; the rest is corroboration.
2. **NVIDIA's own packaging agrees.** The L4T debs read
   `/proc/device-tree/compatible` and refuse to unpack anywhere else. Getting
   them into a build chroot means defeating that check. On the device they
   install normally. The licence-clean path is also the path that fights the
   tooling less.
3. **Kernel coupling.** The out-of-tree modules build against the running
   kernel's headers. Built at image time they are stale the moment the user
   takes a kernel update; built on the device through DKMS they are rebuilt
   automatically.

## What ships in the image

Only this directory's contents, under `/usr/lib/jetson-l4t`: shell scripts we
wrote, and patches against NVIDIA's `nvidia-oot` tree (MIT/GPL sources — the
same patches `meta-tegra` carries) plus `tegra-udrm-gbm` and `egl-gbm`. No
NVIDIA binaries. Plus one systemd unit and a `blacklist nouveau` modprobe
snippet.

## What the patches are for

`nvidia-kernel-oot` r36.5 dropped T194 (Xavier is EOL there). The `dkms/`
patches restore it: `mc-utils`, the HAL/rmconfig tables, an NVRM-only probe
path, `host1x-fence` device IDs, plus adaptations to kernel 6.18 APIs.
Firmware for GV11B does not exist in 36.x at all and is taken from L4T 35.6.2,
the last T194 release — a version split the installer handles.

## Failure behaviour

If the install fails the machine still boots; it just comes up on mainline
without CUDA. The stamp file `/var/lib/jetson-l4t/.installed` is written only
on success, so the unit retries on the next boot. The full log lands in
`/var/log/jetson-l4t-install.log` and in the journal.

## Status

The board this was developed against is `jetson-agx-xavier` (`.wip`).
The extension has been exercised as build-time chroot installation; the
first-boot path is a rearrangement of those same scripts and has not yet had a
full clean-image validation run. Treat it as staging.
