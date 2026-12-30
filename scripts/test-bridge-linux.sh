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
# A TCP port that accepts connections and never answers.
SILENT_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
python3 -c "
import socket,time
s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
s.bind(('127.0.0.1',$SILENT_PORT));s.listen(8);c=[]
while True: c.append(s.accept()[0])
" &
SILENT_PID=$!
trap 'kill $SILENT_PID 2>/dev/null || true' EXIT
sleep 0.5
RS_SILENT_PORT="$SILENT_PORT" RS_FAKE_PAIRING="$FAKE" RS_FAKE_PAIRING_STRINGS="$FAKE.strings" "$BIN"
