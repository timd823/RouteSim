#!/usr/bin/env bash
# Compiles the C bridge against a native idevice build and runs the device-free tests.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-idevice.sh" native
IDEVICE="${IDEVICE_WORK:-$ROOT/.build-idevice}"
# Stand-in for the iPhone in the pairing-by-code tests. It uses idevice's client role, which
# (unlike a real iPhone) sends no UDID, so it is built from a copy with that one field added.
SIM="$IDEVICE/sim-src"
rm -rf "$SIM"
mkdir -p "$SIM"
git -C "$IDEVICE" archive HEAD | tar -x -C "$SIM"
MARK='"remotepairing_serial_number": "AAAAAAAAAAAA",'
sed -i.bak "s/^            $MARK/&\n            \"remotepairing_udid\": \"00008150-TEST\",/" "$SIM/idevice/src/remote_pairing/mod.rs"
grep -q 00008150-TEST "$SIM/idevice/src/remote_pairing/mod.rs"
mkdir -p "$SIM/ffi/examples"
cp "$ROOT/Tests/PairingSimulator/pair_sim.rs" "$SIM/ffi/examples/"
cp "$IDEVICE/Cargo.lock" "$SIM/" 2>/dev/null || true
FEATURES="$(sed -n 's/^FEATURES="\(.*\)"$/\1/p' "$ROOT/scripts/build-idevice.sh")"
(cd "$SIM/ffi" && CARGO_TARGET_DIR="$IDEVICE/target/sim" \
  cargo build --no-default-features --features "$FEATURES" --example pair_sim)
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
RS_PAIR_SIM="$IDEVICE/target/sim/debug/examples/pair_sim" RS_CODE_FILE="$ROOT/.build-idevice/pair-code" \
  RS_SILENT_PORT="$SILENT_PORT" RS_FAKE_PAIRING="$FAKE" RS_FAKE_PAIRING_STRINGS="$FAKE.strings" "$BIN"
