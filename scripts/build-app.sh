#!/bin/sh
# Builds build/Nacre.app, or the path in $APP. Builds libghostty first if it is
# missing. Signs with $SIGN_IDENTITY if set, otherwise for this Mac only.
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
unset SDKROOT
ghostty=vendor/ghostty
[ -d $ghostty/macos/GhosttyKit.xcframework ] || ./scripts/build-ghostty.sh

zig build -Doptimize=safe -Dtarget=aarch64-macos.14.0
xcrun swift build -c release

app=${APP:-build/Nacre.app}
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp app/Info.plist "$app/Contents/"
cp .build/release/Nacre "$app/Contents/MacOS/"
# Not Ghostty's shell integration: Nacre only runs ssh, and parts of it are GPL.
mkdir "$app/Contents/Resources/ghostty"
cp -R $ghostty/zig-out/share/ghostty/themes "$app/Contents/Resources/ghostty/"
cp -R $ghostty/zig-out/share/terminfo "$app/Contents/Resources/"
cp LICENSE app/THIRD-PARTY-NOTICES.txt "$app/Contents/Resources/"
cp app/Icon/Nacre.icns "$app/Contents/Resources/"
cp app/Fonts/* "$app/Contents/Resources/"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
else
  codesign --force --sign - "$app"
fi
echo "Built $app"
