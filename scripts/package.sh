#!/bin/sh
# Makes dist/Nacre-<version>.zip for a GitHub release.
#
#   SIGN_IDENTITY   "Developer ID Application: ..." certificate name
#   NOTARY_PROFILE  profile saved with `xcrun notarytool store-credentials`
#
# Without the first two, macOS blocks the app on other people's Macs.
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' app/Info.plist)
app=dist/Nacre.app
zip=dist/Nacre-$version.zip
mkdir -p dist
rm -f "$zip"

zig build test
APP=$app ./scripts/build-app.sh
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" "$zip"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  : "${SIGN_IDENTITY:?notarizing needs SIGN_IDENTITY too}"
  xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
  # Fails if Apple rejected it. The ticket goes in the app, so zip it again.
  xcrun stapler staple "$app"
  spctl --assess --type execute --verbose "$app"
  rm "$zip"
  ditto -c -k --keepParent "$app" "$zip"
else
  echo "warning: not notarized, so macOS will block it on other Macs" >&2
fi

sha=$(shasum -a 256 "$zip" | cut -d' ' -f1)
echo "$zip"
echo "sha256 $sha"
