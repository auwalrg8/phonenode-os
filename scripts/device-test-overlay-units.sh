#!/usr/bin/env bash
# Check the systemd and udev parts of the Samsung S20+ overlay off-device
# (T4.2, T3.13), in a Debian trixie container (the rootfs release):
#  - systemd-analyze verify accepts every unit, with the overlay installed;
#  - the preset enables exactly charge-limit, wifi-mac and the thermal timer
#    (systemctl --root, as the image build does);
#  - udevadm verify accepts the fb-panel rule;
#  - with --dtbs DIR: the DECON node the rule matches exists in every SoC DTB
#    of a kernel build. KERNELS=="19050000.decon_f" is the platform device
#    name, which 4.19's of_device_make_bus_id() builds as "%llx.%pOFn": the
#    translated reg address, a dot, and the node name up to the '@'. Samsung
#    writes the node as decon_f@0x19050000, so the check looks for node name
#    decon_f with reg at 0x19050000 (root node, #address-cells 2), not for the
#    literal unit address.
# What it can't check off-device: that udev really links /dev/fb-panel (needs
# the DECON device; first real boot, docs/build/03-device-display.md).
#
# Runs on the test server with Docker: container phonenode-device-test-*,
# labels org.phonenode.owner=device and project=phonenode, --cpus 2
# --memory 2g, --rm. Needs network for apt inside the container only.
#
# Usage: scripts/device-test-overlay-units.sh [--dtbs KERNEL_ARTIFACTS/dtbs]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
IMAGE="debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"
OVERLAY="${REPO_DIR}/device/samsung-y2s/overlay"

dtbs=""
while (( $# )); do
    case "$1" in
        --dtbs) dtbs="$(cd "${2:?--dtbs needs a directory}" && pwd)"; shift 2 ;;
        *) echo "usage: $0 [--dtbs DIR]" >&2; exit 2 ;;
    esac
done
[[ -d "${OVERLAY}" ]] || { echo "missing ${OVERLAY}" >&2; exit 1; }

mounts=(-v "${OVERLAY}:/overlay:ro")
[[ -n "${dtbs}" ]] && mounts+=(-v "${dtbs}:/dtbs:ro")

out="$(mktemp)"
trap 'rm -f "${out}"' EXIT
# -i: the test script comes in on stdin (without it bash -s runs nothing).
(docker run -i --rm --name "phonenode-device-test-units-$$" \
    --label org.phonenode.owner=device --label project=phonenode \
    --cpus 2 --memory 2g \
    "${mounts[@]}" "${IMAGE}" bash -s <<'INNER'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq > /dev/null
apt-get install -y -qq --no-install-recommends systemd udev device-tree-compiler > /dev/null

pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }

# Install the overlay into the container's own root (throwaway), so
# systemd-analyze finds the ExecStart programs where the units expect them.
cp -a /overlay/. /
units=(phonenode-charge-limit.service phonenode-wifi-mac.service phonenode-thermal.service phonenode-thermal.timer)
for x in /opt/phonenode/device/charge-limit /opt/phonenode/device/wifi-mac /opt/phonenode/device/thermal /usr/lib/phonenode/display-refresh; do
    [[ -x "${x}" ]] && ok "executable: ${x}" || bad "not executable: ${x}"
done

for u in "${units[@]}"; do
    if systemd-analyze verify "/etc/systemd/system/${u}" > "/tmp/verify-${u}.txt" 2>&1; then
        ok "systemd-analyze verify ${u}"
    else
        bad "systemd-analyze verify ${u}"; cat "/tmp/verify-${u}.txt"
    fi
done

# Preset into an empty root, as the image build does.
R=/tmp/root; mkdir -p "${R}"; cp -a /overlay/. "${R}/"
systemctl --root="${R}" preset "${units[@]}" > /tmp/preset.txt 2>&1 || { bad "systemctl preset failed"; cat /tmp/preset.txt; }
W="${R}/etc/systemd/system"
[[ -L "${W}/multi-user.target.wants/phonenode-charge-limit.service" ]] && ok "preset enables charge-limit" || bad "charge-limit not enabled"
[[ -L "${W}/multi-user.target.wants/phonenode-wifi-mac.service" ]] && ok "preset enables wifi-mac" || bad "wifi-mac not enabled"
[[ -L "${W}/timers.target.wants/phonenode-thermal.timer" ]] && ok "preset enables the thermal timer" || bad "thermal timer not enabled"
n="$(find "${W}" -path '*.wants/*' -name 'phonenode-thermal.service' | wc -l)"
(( n == 0 )) && ok "thermal.service itself is not enabled (the timer starts it)" || bad "thermal.service enabled directly"

rule=/etc/udev/rules.d/70-phonenode-fb-panel.rules
if udevadm verify --resolve-names=never "${rule}" > /tmp/udev-verify.txt 2>&1; then
    ok "udevadm verify ${rule##*/}"
else
    bad "udevadm verify ${rule##*/}"; cat /tmp/udev-verify.txt
fi
grep -q 'KERNELS=="19050000.decon_f"' "${rule}" && ok "rule matches the panel DECON by name" || bad "rule no longer names 19050000.decon_f"

if [[ -d /dtbs ]]; then
    # The kernel build's dtbs/ holds the Exynos 990 SoC DTBs (dtb.img input).
    mapfile -t files < <(find /dtbs -name '*.dtb' | sort)
    if (( ${#files[@]} == 0 )); then
        bad "no .dtb files under --dtbs"
    else
        for f in "${files[@]}"; do
            # A top-level node (one tab) named decon_f@..., whose reg starts
            # with <0x00 0x19050000.
            if dtc -q -I dtb -O dts "${f}" 2> /dev/null | awk '
                    /^\tdecon_f@[^ ]* \{$/ { inside = 1; next }
                    inside && /^\t\};$/   { inside = 0 }
                    inside && /^\t\treg = <0x0+ 0x19050000 / { found = 1 }
                    END { exit !found }'; then
                ok "DT: decon_f with reg 0x19050000 (device 19050000.decon_f) in ${f#/dtbs/}"
            else
                bad "DT: no decon_f node with reg 0x19050000 in ${f#/dtbs/}"
            fi
        done
    fi
else
    echo "SKIP: DT node check (no --dtbs)"
fi

echo "RESULT: ${pass} passed, ${fail} failed"
(( fail == 0 ))
INNER
) | tee "${out}"
# An empty run must not pass.
grep -q '^RESULT: [0-9]* passed, 0 failed$' "${out}" || { echo "no passing RESULT line" >&2; exit 1; }
