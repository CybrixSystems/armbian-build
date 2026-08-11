#!/bin/bash
# Make CUDA's headers compile against glibc 2.41+.
#
# glibc 2.41 added the C23 functions cospi/sinpi/tanpi/rsqrt (and the float
# variants) to <math.h>, declared with __THROW. CUDA's crt/math_functions.h
# declares the same names WITHOUT an exception specification, so every
# compilation unit that pulls in both dies with:
#
#   /usr/include/aarch64-linux-gnu/bits/mathcalls.h:83: error: exception
#   specification is incompatible with that of previous function "cospi"
#   (declared at .../crt/math_functions.h)
#
# This affects BOTH CUDA 12.6 (L4T feed) and 12.9 (sbsa repo) — upgrading the
# toolkit does not fix it. Ubuntu 26.04 ships glibc 2.43, so it is unavoidable
# here.
#
# Not fixable from the command line: glibc gates those declarations on
# __GLIBC_USE(IEC_60559_FUNCS_EXT_C23), which bits/libc-header-start.h #undefs
# and recomputes from __USE_GNU — and _GNU_SOURCE is mandatory for libstdc++.
#
# So patch the CUDA header instead: adding noexcept makes its declaration match
# what glibc already provides. Semantics are unchanged; the device-side
# implementations are untouched.
set -euo pipefail

patched_any=0

for hdr in /usr/local/cuda-*/targets/*/include/crt/math_functions.h; do
	[[ -f "${hdr}" ]] || continue

	if grep -qE '^\s*extern __DEVICE_FUNCTIONS_DECL__ __device_builtin__ +(double|float) +(rsqrt|sinpi|cospi|tanpi)f?\([^)]*\) noexcept;' "${hdr}"; then
		echo "--- $(basename "$(dirname "$(dirname "$(dirname "${hdr}")")")"): already patched"
		patched_any=1
		continue
	fi

	cp -n "${hdr}" "${hdr}.orig"
	sed -i -E 's/^(extern __DEVICE_FUNCTIONS_DECL__ __device_builtin__ +(double|float) +(rsqrt|rsqrtf|sinpi|sinpif|cospi|cospif|tanpi|tanpif)\([^)]*\));/\1 noexcept;/' "${hdr}"

	n="$(grep -cE '^\s*extern __DEVICE_FUNCTIONS_DECL__ __device_builtin__ +(double|float) +(rsqrt|sinpi|cospi|tanpi)f?\([^)]*\) noexcept;' "${hdr}")"
	if [[ "${n}" -lt 4 ]]; then
		echo "!!! ${hdr}: only ${n} declarations patched — header layout changed?"
		echo "!!! Native CUDA compilation on this image will fail. Original kept at ${hdr}.orig"
		exit 1
	fi
	echo "--- ${hdr}: ${n} declarations given noexcept"
	patched_any=1
done

if [[ "${patched_any}" -eq 0 ]]; then
	echo "!!! no crt/math_functions.h found under /usr/local/cuda-*"
	exit 1
fi
