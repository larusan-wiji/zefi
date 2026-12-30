#!/bin/bash
# Makes dist/Zefi.dmg for sharing. It always builds without a Google client, so nobody's sign-in details are inside.
set -euo pipefail
cd "$(dirname "$0")"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/source" "$work/disk" dist
cp -R build.sh Zefi.icns Sources Localization "$work/source/"
env -u ZEFI_OAUTH_CLIENT_JSON "$work/source/build.sh"
[[ ! -e "$work/source/Zefi.app/Contents/Resources/ZefiOAuthClient.json" ]] || { echo "Stopped: a Google client is inside the app."; exit 1; }
strip -S -x "$work/source/Zefi.app/Contents/MacOS/Zefi"
codesign --force --sign - "$work/source/Zefi.app"
mv "$work/source/Zefi.app" "$work/disk/"
ln -s /Applications "$work/disk/Applications"
hdiutil create -quiet -volname Zefi -srcfolder "$work/disk" -fs HFS+ -format UDZO -ov dist/Zefi.dmg
hdiutil verify -quiet dist/Zefi.dmg
echo "dist/Zefi.dmg"; shasum -a 256 dist/Zefi.dmg | cut -d' ' -f1
