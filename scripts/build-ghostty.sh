#!/bin/sh
# Builds GhosttyKit.xcframework (arm64/native) from the pinned submodule.
set -eu
cd "$(dirname "$0")/../vendor/ghostty"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
unset SDKROOT
xcrun metal --version >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
zig build -Doptimize=ReleaseFast -Demit-xcframework=true -Dxcframework-target=native \
  -Demit-macos-app=false -Dsentry=false -Di18n=false
