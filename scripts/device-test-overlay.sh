#!/usr/bin/env bash
# Test the Samsung S20+ overlay scripts (T4.2) against fake sysfs trees.
# Runs anywhere with bash, coreutils and awk: no phone, no root, no systemd.
# The scripts take PHONENODE_SYSFS / PHONENODE_*_CONF overrides for this.
#
# Usage: scripts/device-test-overlay.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
D="$(cd "${SCRIPT_DIR}/.." && pwd)/device/samsung-y2s/overlay/opt/phonenode/device"
W="$(mktemp -d)"
trap 'rm -rf -- "${W}"' EXIT

PASS=0; FAIL=0
check() {   # check <name> <condition as a command...>
    local name="$1"; shift
    if "$@"; then PASS=$((PASS + 1)); echo "PASS ${name}"; else FAIL=$((FAIL + 1)); echo "FAIL ${name}"; fi
}
has() { grep -q -- "$2" <<< "$1"; }

# --- Nothing present (QEMU, other phones): every script is a no-op ---------
mkdir -p "${W}/empty"
export PHONENODE_SYSFS="${W}/empty" PHONENODE_POWER_CONF=/nonexistent PHONENODE_THERMAL_CONF=/nonexistent
out="$("${D}/charge-limit")"; check "charge-limit no-op" has "${out}" "nothing to do"
out="$("${D}/wifi-mac")";     check "wifi-mac no-op" has "${out}" "nothing to do"
out="$("${D}/thermal")";      check "thermal no-op" has "${out}" "nothing to do"

# --- Charge limit -------------------------------------------------------------
S="${W}/bat"; B="${S}/class/power_supply/battery"; mkdir -p "${B}"
echo 0 > "${B}/batt_full_capacity"; echo 0 > "${B}/store_mode"; echo 64 > "${B}/capacity"; echo Charging > "${B}/status"
export PHONENODE_SYSFS="${S}"
out="$("${D}/charge-limit")"
check "charge-limit writes 80" [ "$(cat "${B}/batt_full_capacity")" = 80 ]
check "charge-limit leaves store_mode" [ "$(cat "${B}/store_mode")" = 0 ]
check "charge-limit log" has "${out}" "stops at 80% and resumes at 78%"
printf 'CHARGE_LIMIT=85\n' > "${W}/power.conf"
PHONENODE_POWER_CONF="${W}/power.conf" "${D}/charge-limit" > /dev/null
check "charge-limit reads the config" [ "$(cat "${B}/batt_full_capacity")" = 85 ]
printf 'CHARGE_LIMIT=abc\n' > "${W}/power.conf"
out="$(PHONENODE_POWER_CONF="${W}/power.conf" "${D}/charge-limit")"
check "charge-limit rejects bad config" has "${out}" "is not 0-100"
check "charge-limit bad config changes nothing" [ "$(cat "${B}/batt_full_capacity")" = 85 ]
rm "${B}/batt_full_capacity"
out="$("${D}/charge-limit")"
check "charge-limit store_mode fallback" [ "$(cat "${B}/store_mode")" = 1 ]
check "charge-limit fallback log" has "${out}" "store mode"

# --- Wi-Fi MAC -------------------------------------------------------------------
S="${W}/wifi"; mkdir -p "${S}/wifi"; : > "${S}/wifi/mac_addr"
printf '0123456789abcdef0123456789abcdef\n' > "${W}/mid1"
printf 'fedcba9876543210fedcba9876543210\n' > "${W}/mid2"
export PHONENODE_SYSFS="${S}"
PHONENODE_MACHINE_ID="${W}/mid1" "${D}/wifi-mac" > /dev/null; m1="$(cat "${S}/wifi/mac_addr")"
PHONENODE_MACHINE_ID="${W}/mid1" "${D}/wifi-mac" > /dev/null; m1b="$(cat "${S}/wifi/mac_addr")"
PHONENODE_MACHINE_ID="${W}/mid2" "${D}/wifi-mac" > /dev/null; m2="$(cat "${S}/wifi/mac_addr")"
is_mac() { [[ "$1" =~ ^[0-9a-f]{2}(:[0-9a-f]{2}){5}$ ]]; }
check "wifi-mac format" is_mac "${m1}"
check "wifi-mac locally administered unicast" [ $(( 16#${m1:0:2} & 3 )) -eq 2 ]
check "wifi-mac stable for one machine-id" [ "${m1}" = "${m1b}" ]
check "wifi-mac differs per machine-id" [ "${m1}" != "${m2}" ]
check "wifi-mac doesn't expose machine-id" [ "${m1//:/}" != "0123456789ab" ]
: > "${S}/wifi/mac_addr"; printf 'uninitialized\n' > "${W}/mid3"
out="$(PHONENODE_MACHINE_ID="${W}/mid3" "${D}/wifi-mac")"
check "wifi-mac skips unset machine-id" has "${out}" "not set up yet"
mkdir -p "${S}/class/net/wlan0"; echo 0x1003 > "${S}/class/net/wlan0/flags"
out="$(PHONENODE_MACHINE_ID="${W}/mid1" "${D}/wifi-mac")"
check "wifi-mac warns when wlan0 is up" has "${out}" "already up"

# --- Thermal ---------------------------------------------------------------------
S="${W}/th"; export PHONENODE_SYSFS="${S}" PHONENODE_THERMAL_STATE="${W}/capped"
for i in 0 1 2; do mkdir -p "${S}/class/thermal/thermal_zone${i}"; done
echo BIG > "${S}/class/thermal/thermal_zone0/type"; echo 50000 > "${S}/class/thermal/thermal_zone0/temp"
echo MID > "${S}/class/thermal/thermal_zone1/type"; echo 48500 > "${S}/class/thermal/thermal_zone1/temp"
echo G3D > "${S}/class/thermal/thermal_zone2/type"   # no temp file: skipped
for c in 4 6; do
    f="${S}/devices/system/cpu/cpu${c}/cpufreq"; mkdir -p "${f}"
    echo "507000 1248000 1898000 2002000 2210000 2600000" > "${f}/scaling_available_frequencies"
    echo 2600000 > "${f}/cpuinfo_max_freq"; echo 2600000 > "${f}/scaling_max_freq"
done
out="$("${D}/thermal")"
check "thermal log line" has "${out}" "BIG=50.0 MID=48.5 (max BIG)"
printf 'THERMAL_CAP_ENABLE=yes\nTHERMAL_CAP_ABOVE_C=75\nTHERMAL_CAP_RELEASE_C=65\nTHERMAL_CAP_CPUS="4 6"\nTHERMAL_CAP_MAX_KHZ=2100000\n' > "${W}/th.conf"
export PHONENODE_THERMAL_CONF="${W}/th.conf"
"${D}/thermal" > /dev/null
check "thermal no cap when cool" [ "$(cat "${S}/devices/system/cpu/cpu6/cpufreq/scaling_max_freq")" = 2600000 ]
echo 80000 > "${S}/class/thermal/thermal_zone0/temp"
out="$("${D}/thermal")"
check "thermal caps cpu4 to nearest step" [ "$(cat "${S}/devices/system/cpu/cpu4/cpufreq/scaling_max_freq")" = 2002000 ]
check "thermal caps cpu6" [ "$(cat "${S}/devices/system/cpu/cpu6/cpufreq/scaling_max_freq")" = 2002000 ]
check "thermal cap log" has "${out}" "capping"
echo 70000 > "${S}/class/thermal/thermal_zone0/temp"
"${D}/thermal" > /dev/null
check "thermal keeps cap in hysteresis band" [ "$(cat "${S}/devices/system/cpu/cpu6/cpufreq/scaling_max_freq")" = 2002000 ]
echo 60000 > "${S}/class/thermal/thermal_zone0/temp"
out="$("${D}/thermal")"
check "thermal releases cap" [ "$(cat "${S}/devices/system/cpu/cpu6/cpufreq/scaling_max_freq")" = 2600000 ]
check "thermal release log" has "${out}" "releasing"

echo "passed ${PASS}, failed ${FAIL}"
[[ ${FAIL} -eq 0 ]]
