#!/usr/bin/env bash
# Rebuilds an iPhone without Wi-Fi out of two network namespaces and runs Tests/BridgeLinkTest/route.c
# in it: "utun9" leads to the device, but the route for 10.7.0.1 points to "pdp0" (mobile data).
# Needs root and iproute2, and a finished `scripts/build-idevice.sh native`.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/.build-idevice/routetest"
cc -Wall -Wextra -Werror -std=c11 -D_DEFAULT_SOURCE \
  -I "$ROOT/RouteSim/Bridge" -I "$ROOT/Vendor/idevice/include" \
  "$ROOT/RouteSim/Bridge/RSBridge.c" "$ROOT/Tests/BridgeLinkTest/route.c" \
  "$ROOT/Vendor/idevice/lib/libidevice_ffi.a" -lpthread -ldl -lm -o "$BIN"
SUDO=""; [ "$(id -u)" = 0 ] || SUDO="sudo"
APP="rsapp$$"; PHONE="rsphone$$"
cleanup() {
  $SUDO ip netns pids "$PHONE" 2>/dev/null | xargs -r $SUDO kill 2>/dev/null || true
  $SUDO ip netns del "$APP" 2>/dev/null || true
  $SUDO ip netns del "$PHONE" 2>/dev/null || true
}
trap cleanup EXIT
$SUDO ip netns add "$APP"
$SUDO ip netns add "$PHONE"
$SUDO ip link add utun9 netns "$APP" type veth peer name dev0 netns "$PHONE"
$SUDO ip -n "$PHONE" addr add 10.7.0.1/30 dev dev0
$SUDO ip -n "$PHONE" link set dev0 up
$SUDO ip -n "$APP" addr add 10.7.0.2/30 dev utun9
$SUDO ip -n "$APP" link set utun9 up
$SUDO ip -n "$APP" link add pdp0 type bridge
$SUDO ip -n "$APP" addr add 100.64.0.2/32 dev pdp0
$SUDO ip -n "$APP" link set pdp0 up
$SUDO ip -n "$APP" route add 10.7.0.1/32 dev pdp0
$SUDO ip netns exec "$PHONE" python3 "$ROOT/Tests/PairingSimulator/service_sim.py" 52107 50000 &
sleep 1
$SUDO ip netns exec "$APP" "$BIN"
