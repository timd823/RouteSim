#!/bin/bash
# Builds RouteSim and its location test for the iPhone simulator (Apple silicon and Intel).
set -euo pipefail
cd "$(dirname "$0")/.."
sudo xcode-select -s "$(ls -d /Applications/Xcode_26*.app | sort -V | tail -1)/Contents/Developer"
mkdir -p Vendor/idevice/include Vendor/idevice/lib
curl -fsSL -o xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
unzip -qo xcodegen.zip -d "$RUNNER_TEMP"
"$RUNNER_TEMP/xcodegen/bin/xcodegen" generate --spec simulation.yml
xcodebuild -project RouteSim.xcodeproj -scheme RouteSim -configuration Debug \
  -destination "generic/platform=iOS Simulator" -derivedDataPath build ARCHS="${1:-arm64 x86_64}" ONLY_ACTIVE_ARCH=NO COMPILER_INDEX_STORE_ENABLE=NO \
  build-for-testing > build.log 2>&1 || { grep -E "error:" build.log | sort -u; tail -20 build.log; exit 1; }
grep -E "\.swift.*warning:" build.log | sed "s|$PWD/||" | sort -u || true
