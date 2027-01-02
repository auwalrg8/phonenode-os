#!/usr/bin/env bash
# Test device/samsung-y2s/overlay/usr/lib/phonenode/display-refresh (T3.13)
# against a real Xorg (dummy video driver, so DAMAGE and DPMS behave as in the
# kiosk) in a Debian trixie container, with the
# framebuffer ioctls replaced by log lines (PHONENODE_FB_DRYRUN=1).
#
# Checks: it starts (libX11/libXdamage/libXext found, DAMAGE present), pans
# once at start, pans after the root window changes, stays idle without
# damage, caps a burst of drawing below 60 pans a second, stops panning while
# DPMS is off and pans again when DPMS comes back on, and exits when the X
# server goes away.
#
# DPMS: Xorg only offers the extension when the video driver has a DPMS hook
# (fbdev, the kiosk's driver, has one; dummy has not). So the first run checks
# the no-DPMS fallback, and a second run loads a stand-in libXext (built here,
# found first through LD_LIBRARY_PATH) whose DPMSInfo reads "level state" from a
# file: it walks On -> Off -> On, Standby, and DPMS disabled, with real Xorg
# damage events. xset dpms force off/on on Xorg fbdev (the virtual phone) is
# the end-to-end check of the same path.
#
# Runs on the test server with Docker: container phonenode-device-test-*,
# labels org.phonenode.owner=device and project=phonenode, --cpus 2
# --memory 2g, --rm. Needs network for apt inside the container only.
#
# Usage: scripts/device-test-display-refresh.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
IMAGE="debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"
TOOL="device/samsung-y2s/overlay/usr/lib/phonenode/display-refresh"

[[ -f "${REPO_DIR}/${TOOL}" ]] || { echo "missing ${TOOL}" >&2; exit 1; }

out="$(mktemp)"
trap 'rm -f "${out}"' EXIT
# -i: the test script comes in on stdin (without it bash -s runs nothing).
(docker run -i --rm --name "phonenode-device-test-display-$$" \
    --label org.phonenode.owner=device --label project=phonenode \
    --cpus 2 --memory 2g \
    -v "${REPO_DIR}/${TOOL}:/usr/lib/phonenode/display-refresh:ro" \
    "${IMAGE}" bash -s <<'INNER'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq > /dev/null
apt-get install -y -qq --no-install-recommends xserver-xorg-core xserver-xorg-video-dummy x11-xserver-utils x11-apps python3 libxdamage1 libxext6 gcc libc6-dev > /dev/null

pass=0; fail=0
ok()   { echo "PASS: $*"; pass=$((pass + 1)); }
bad()  { echo "FAIL: $*"; fail=$((fail + 1)); }
pans() { grep -c 'dry run: pan' "${1:-/tmp/refresh.log}" || true; }

cat > /tmp/dummy.conf <<'CONF'
Section "ServerFlags"
    Option "AutoAddDevices" "false"
    Option "AutoAddGPU" "false"
EndSection
Section "Device"
    Identifier "dummy"
    Driver "dummy"
    VideoRam 32768
EndSection
Section "Monitor"
    Identifier "monitor"
    HorizSync 28.0-80.0
    VertRefresh 48.0-75.0
EndSection
Section "Screen"
    Identifier "screen"
    Device "dummy"
    Monitor "monitor"
    DefaultDepth 24
    SubSection "Display"
        Depth 24
        Modes "1024x768"
    EndSubSection
EndSection
CONF
Xorg :1 -config /tmp/dummy.conf -noreset -nolisten tcp -logfile /tmp/xorg.log > /dev/null 2>&1 &
xvfb=$!
export DISPLAY=:1
for _ in $(seq 50); do xset q > /dev/null 2>&1 && break; sleep 0.1; done

PHONENODE_FB_DRYRUN=1 python3 /usr/lib/phonenode/display-refresh > /tmp/refresh.log 2>&1 &
refresh=$!
sleep 1.5
kill -0 "${refresh}" 2> /dev/null && ok "starts and keeps running" || { bad "did not start"; cat /tmp/refresh.log; grep -E '\(EE\)' /tmp/xorg.log || true; exit 1; }
grep -q 'dry run: unblank' /tmp/refresh.log && ok "unblanks at start" || bad "no unblank at start"
n0="$(pans)"; (( n0 >= 1 )) && ok "pans at start (${n0})" || bad "no pan at start"

sleep 1.5
n1="$(pans)"; (( n1 == n0 )) && ok "idle without damage" || bad "panned without damage (${n0} -> ${n1})"

xsetroot -solid red; sleep 0.5
n2="$(pans)"; (( n2 > n1 )) && ok "pans after damage (${n1} -> ${n2})" || bad "no pan after damage"

# Burst: draw for 2 s as fast as possible, count pans.
end=$((SECONDS + 2)); draws=0
while (( SECONDS < end )); do xsetroot -solid "#$(printf '%06x' $((RANDOM * 256)))"; draws=$((draws + 1)); done
sleep 0.5
n3="$(pans)"; burst=$((n3 - n2))
(( burst >= 2 && burst <= 3 * 60 + 5 )) && ok "burst of ${draws} draws gave ${burst} pans (cap 60/s)" || bad "burst gave ${burst} pans for ${draws} draws"

# Not a pipe: grep -q would exit early and pipefail would count xset's SIGPIPE.
xset q > /tmp/xset-q.txt
if grep -q 'DPMS is' /tmp/xset-q.txt; then
    xset dpms force off; sleep 2.5
    n4="$(pans)"; xsetroot -solid blue; sleep 1.5
    n5="$(pans)"; (( n5 == n4 )) && ok "no pans while DPMS is off" || bad "panned while off (${n4} -> ${n5})"
    grep -q 'display off (DPMS)' /tmp/refresh.log && ok "saw DPMS off" || bad "missed DPMS off"
    xset dpms force on; sleep 2.5
    n6="$(pans)"; (( n6 > n5 )) && ok "pans when DPMS is on again" || bad "no pan after DPMS on"
else
    # Xorg only enables DPMS when the video driver has a DPMS hook: fbdev
    # (the kiosk) has one, dummy does not. Check the fallback here; the
    # On/Off transitions need Xorg fbdev (the virtual phone, T2.12).
    grep -q 'no DPMS extension' /tmp/refresh.log && ok "no DPMS: treats the display as always on" || bad "no DPMS and no fallback message"
fi

# --- DPMS transitions with the stand-in libXext --------------------------
mkdir -p /tmp/fakeext
cat > /tmp/fakeext/fakedpms.c <<'C'
/* Stand-in for libXext's DPMS calls: the state comes from $FAKE_DPMS,
 * "level state" (level 0 On, 1 Standby, 2 Suspend, 3 Off; state 1 enabled). */
#include <stdio.h>
#include <stdlib.h>
int DPMSQueryExtension(void *dpy, int *ev, int *err)
{
	(void)dpy; *ev = 0; *err = 0; return 1;
}
int DPMSInfo(void *dpy, unsigned short *level, unsigned char *state)
{
	int l = 0, s = 1;
	FILE *f = fopen(getenv("FAKE_DPMS"), "r");
	(void)dpy;
	if (f) { if (fscanf(f, "%d %d", &l, &s) != 2) { l = 0; s = 1; } fclose(f); }
	*level = (unsigned short)l; *state = (unsigned char)s;
	return 1;
}
C
gcc -shared -fPIC -Wall -Werror -o /tmp/fakeext/libXext.so.6 /tmp/fakeext/fakedpms.c
echo "0 1" > /tmp/dpms
L=/tmp/refresh2.log
FAKE_DPMS=/tmp/dpms LD_LIBRARY_PATH=/tmp/fakeext PHONENODE_FB_DRYRUN=1 python3 /usr/lib/phonenode/display-refresh > "${L}" 2>&1 &
refresh2=$!
sleep 1.5
if kill -0 "${refresh2}" 2> /dev/null && ! grep -q 'no DPMS extension' "${L}"; then ok "stand-in DPMS loaded"; else bad "stand-in DPMS not used"; cat "${L}"; fi
p0="$(pans "${L}")"
echo "3 1" > /tmp/dpms; sleep 1.5
grep -q 'display off (DPMS)' "${L}" && ok "sees DPMS Off" || bad "missed DPMS Off"
p1="$(pans "${L}")"; xsetroot -solid blue; sleep 1.5
p2="$(pans "${L}")"; (( p2 == p1 )) && ok "no pans while Off, despite damage" || bad "panned while Off (${p1} -> ${p2})"
echo "0 1" > /tmp/dpms; sleep 1.5
grep -q 'display on again (DPMS)' "${L}" && ok "sees DPMS On again" || bad "missed DPMS On"
p3="$(pans "${L}")"; (( p3 > p2 )) && ok "pans when On again (${p2} -> ${p3})" || bad "no pan after On"
echo "1 1" > /tmp/dpms; sleep 1.5
p4="$(pans "${L}")"; xsetroot -solid green; sleep 1
p5="$(pans "${L}")"; (( p5 == p4 )) && ok "Standby counts as off" || bad "panned in Standby (${p4} -> ${p5})"
echo "3 0" > /tmp/dpms; sleep 1.5
p6="$(pans "${L}")"; (( p6 > p5 )) && ok "DPMS disabled counts as on (${p5} -> ${p6})" || bad "no pan with DPMS disabled"
xsetroot -solid gray; sleep 0.5
p7="$(pans "${L}")"; (( p7 > p6 )) && ok "pans on damage with DPMS disabled" || bad "no pan on damage with DPMS disabled"

kill "${xvfb}"; sleep 1.5
for r in "${refresh}" "${refresh2}"; do
    if kill -0 "${r}" 2> /dev/null; then bad "pid ${r} still running after X went away"; kill "${r}"; else ok "pid ${r} exits when X goes away"; fi
done

echo "--- refresher logs (tail)"; tail -n 3 /tmp/refresh.log; tail -n 6 /tmp/refresh2.log
echo "RESULT: ${pass} passed, ${fail} failed"
(( fail == 0 ))
INNER
) | tee "${out}"
# An empty run must not pass.
grep -q '^RESULT: [0-9]* passed, 0 failed$' "${out}" || { echo "no passing RESULT line" >&2; exit 1; }
