#!/usr/bin/env bash
# Builds the idevice FFI static library and header into Vendor/idevice.
#   scripts/build-idevice.sh            # iOS device (aarch64-apple-ios), needs a Mac
#   scripts/build-idevice.sh native     # host build, used by the Linux bridge test
set -euo pipefail

IDEVICE_REPO="https://github.com/jkcoxson/idevice"
# Pinned so every build uses the same, tested library.
IDEVICE_REV="b907d7887b8c71290970c94972ece1dc1d1bbe6a"
FEATURES="ring,tcp,core_device_proxy,tunnel_tcp_stack,rsd,dvt,location_simulation,mobile_image_mounter,tss,heartbeat,core_device"

TARGET="${1:-aarch64-apple-ios}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${IDEVICE_WORK:-$ROOT/.build-idevice}"
OUT="$ROOT/Vendor/idevice"

if [ ! -d "$WORK/.git" ]; then
  git init -q "$WORK"
  git -C "$WORK" remote add origin "$IDEVICE_REPO"
fi
git -C "$WORK" fetch -q --depth 1 origin "$IDEVICE_REV"
git -C "$WORK" checkout -q --force FETCH_HEAD
# RouteSim's own FFI additions: location with and without speed, and connecting through the VPN
# interface.
for MODULE in rs_motion rs_dvt rs_net; do
  cp "$ROOT/native/$MODULE.rs" "$WORK/ffi/src/$MODULE.rs"
  echo "pub mod $MODULE;" >> "$WORK/ffi/src/lib.rs"
done
TUNNEL="$WORK/ffi/src/tunnel_provider.rs"
sed -i.bak 's/tokio::net::TcpStream::connect(/crate::rs_net::connect(/' "$TUNNEL"
rm -f "$TUNNEL.bak"
grep -q 'crate::rs_net::connect(tunnel_addr)' "$TUNNEL"
sed -i.bak -e 's/^async fn finish_tunnel(/pub(crate) async fn finish_tunnel(/' \
  -e 's/^fn write_result(/pub(crate) fn write_result(/' "$TUNNEL"
# An internal error of the library must not end the app: unwind instead of abort, and stop at
# the border to C.
RUNTIME="$WORK/ffi/src/lib.rs"
sed -i.bak -e 's/^    LOCAL_RUNTIME.block_on(fut)$/    crate::rs_net::contain(|| LOCAL_RUNTIME.block_on(fut))/' \
  -e 's/^    rx.recv().expect("runtime worker panicked")$/    crate::rs_net::contain(|| rx.recv().expect("runtime worker panicked"))/' "$RUNTIME"
rm -f "$TUNNEL.bak" "$RUNTIME.bak"
[ "$(grep -c 'crate::rs_net::contain' "$RUNTIME")" = 2 ]
[ "$(grep -c '^pub(crate).* fn \(finish_tunnel\|write_result\)(' "$TUNNEL")" = 2 ]
export CARGO_PROFILE_RELEASE_PANIC=unwind
# A message that arrives between looking and waiting must not be overlooked.
REMOTE="$WORK/idevice/src/services/dvt/remote_server.rs"
sed -i.bak 's/^            notify\.notify_waiters();$/            notify.notify_one();/' "$REMOTE"
rm -f "$REMOTE.bak"
[ "$(grep -c '^            notify\.notify_one();$' "$REMOTE")" = 1 ]

# The TCP inside the tunnel, with RouteSim's fixes against dropped connections.
JKTCP=jktcp-0.1.8
(cd "$WORK" && cargo fetch -q)
rm -rf "$WORK/$JKTCP"
cp -R "$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/"$JKTCP" | head -1)" "$WORK/$JKTCP"
patch -s -p1 -d "$WORK/$JKTCP" < "$ROOT/native/patches/$JKTCP.patch"
printf '\n[patch.crates-io]\njktcp = { path = "%s" }\n' "$JKTCP" >> "$WORK/Cargo.toml"

cd "$WORK/ffi"
if [ "$TARGET" = "native" ]; then
  cargo build --release --no-default-features --features "$FEATURES"
  LIB="$WORK/target/release/libidevice_ffi.a"
else
  rustup target add "$TARGET"
  export IPHONEOS_DEPLOYMENT_TARGET=17.0
  cargo build --release --target "$TARGET" --no-default-features --features "$FEATURES"
  LIB="$WORK/target/$TARGET/release/libidevice_ffi.a"
fi

mkdir -p "$OUT/include" "$OUT/lib"
cp "$WORK/ffi/idevice.h" "$OUT/include/idevice.h"
cp "$LIB" "$OUT/lib/libidevice_ffi.a"
echo "idevice $IDEVICE_REV ($TARGET) -> $OUT"
