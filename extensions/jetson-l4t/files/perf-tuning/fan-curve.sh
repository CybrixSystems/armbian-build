#!/bin/bash
# Userspace fan curve for Jetson AGX Xavier.
#
# WHY NOT THE KERNEL THERMAL GOVERNOR
# The upstream tegra194 DT pins the fan to exactly one cooling state per trip:
#   cpu-passive -> state 0      cpu-active   -> state 1  (pwm  64)
#   cpu-hot     -> state 2      cpu-critical -> state 3  (pwm 255)
# and cooling-levels are <0 64 128 255>. step_wise only acts on "active" and
# "passive" trips — "hot" and "critical" are notification/shutdown trips that do
# not drive cooling. So through the governor the fan can NEVER exceed pwm 64
# (25% duty), no matter where the trip points are moved. Verified on hardware:
# rewriting trips and forcing re-evaluation left it at state 1 / pwm 64 at 52C.
#
# WHY NOT NVFANCONTROL
# The stock L4T image gets a stronger curve from nvfancontrol, but that needs
# libjetsonpower/nvpmodel, and nvpmodel depends on L4T kernel interfaces absent
# from mainline. It aborts at startup:
#   NVPOWER ERROR (init_libjetsonpower:631): None of the knobs can be found
#
# Hence this: write pwm1 directly, which works (confirmed on hardware).
set -euo pipefail

HWMON=""
for h in /sys/class/hwmon/hwmon*; do
	[[ "$(cat "${h}/name" 2>/dev/null)" == "pwmfan" ]] && { HWMON="${h}"; break; }
done
[[ -n "${HWMON}" ]] || { echo "fan-curve: no pwmfan hwmon device"; exit 1; }
PWM="${HWMON}/pwm1"
[[ -w "${PWM}" ]] || { echo "fan-curve: ${PWM} not writable"; exit 1; }

# Hand the fan over: with the default step_wise policy the governor would keep
# resetting pwm1 to its own state whenever a trip is crossed, fighting us for
# the same register. The critical trip still triggers thermal shutdown in the
# core regardless of policy.
for z in /sys/class/thermal/thermal_zone*; do
	case "$(cat "${z}/type" 2>/dev/null)" in
		CPU-therm|GPU-therm)
			[[ -w "${z}/policy" ]] && echo user_space > "${z}/policy" 2>/dev/null || true
			;;
	esac
done

# Curve: temperature in C -> pwm (0-255). Xavier idles around 48C, so the first
# step has to sit below that or the fan never starts.
#            <38  40+  50+  60+  70+  80+
STEPS_T=(  38  40   50   60   70   80 )
STEPS_P=(   0  96  128  180  220  255 )
HYST=4          # degrees of hysteresis when stepping down
INTERVAL=3      # seconds

hottest() {
	local max=0 t
	for z in /sys/class/thermal/thermal_zone*; do
		case "$(cat "${z}/type" 2>/dev/null)" in
			CPU-therm|GPU-therm|AUX-therm)
				t="$(cat "${z}/temp" 2>/dev/null || echo 0)"
				(( t > max )) && max="${t}"
				;;
		esac
	done
	echo $(( max / 1000 ))
}

target_for() {
	local temp="$1" i pwm=0
	for i in "${!STEPS_T[@]}"; do
		(( temp >= STEPS_T[i] )) && pwm="${STEPS_P[i]}"
	done
	echo "${pwm}"
}

cur=0
echo "fan-curve: started, pwm device ${PWM}"

while :; do
	t="$(hottest)"
	want="$(target_for "${t}")"

	# Only step down once the temperature has fallen HYST below the threshold
	# that justified the current level — otherwise the fan oscillates on the
	# boundary, which is more annoying than a slightly higher duty cycle.
	if (( want < cur )); then
		want_h="$(target_for $(( t + HYST )))"
		(( want_h >= cur )) && want="${cur}"
	fi

	if (( want != cur )); then
		echo "${want}" > "${PWM}"
		cur="${want}"
	fi

	sleep "${INTERVAL}"
done
