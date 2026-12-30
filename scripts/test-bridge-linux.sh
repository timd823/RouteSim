#!/usr/bin/env bash
# Compiles the C bridge against a native idevice build and runs the device-free tests.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-idevice.sh" native
BIN="$ROOT/.build-idevice/bridgetest"
FAKE="$ROOT/.build-idevice/fake-pairing.plist"
cc -Wall -Wextra -Werror -std=c11 -D_DEFAULT_SOURCE \
  -I "$ROOT/RouteSim/Bridge" -I "$ROOT/Vendor/idevice/include" \
  "$ROOT/RouteSim/Bridge/RSBridge.c" "$ROOT/Tests/BridgeLinkTest/main.c" \
  "$ROOT/Vendor/idevice/lib/libidevice_ffi.a" -lpthread -ldl -lm -o "$BIN"
python3 "$ROOT/scripts/make-fake-pairing.py" "$FAKE"
python3 "$ROOT/scripts/make-fake-pairing-strings.py" "$FAKE" "$FAKE.strings"
RS_FAKE_PAIRING="$FAKE" RS_FAKE_PAIRING_STRINGS="$FAKE.strings" "$BIN"
