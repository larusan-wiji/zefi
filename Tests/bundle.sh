#!/bin/bash
# Checks the finished Zefi.app: details, icon, signature, and that nothing private is inside. Run it after build.sh.
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-Zefi.app}"; status=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS: $1"; else echo "FAIL: $1"; status=1; fi; }
plist() { plutil -extract "$1" raw "$APP/Contents/Info.plist"; }
check "K1 name, version and minimum macOS are set" '[[ "$(plist CFBundleName)" == Zefi && -n "$(plist CFBundleShortVersionString)" && "$(plist LSMinimumSystemVersion)" == 14.0 ]]'
check "K2 the app icon is included" '[[ -s "$APP/Contents/Resources/$(plist CFBundleIconFile)" ]]'
check "K3 the signature is valid" 'codesign --verify --strict "$APP"'
check "K4 it runs on macOS 14 and later on Apple silicon and Intel" '[[ "$(lipo -archs "$APP/Contents/MacOS/Zefi" | tr " " "\n" | sort | xargs)" == "arm64 x86_64" ]] && vtool -arch arm64 -show-build "$APP/Contents/MacOS/Zefi" | grep -q "minos 14.0" && vtool -arch x86_64 -show-build "$APP/Contents/MacOS/Zefi" | grep -q "minos 14.0"'
check "K5 only the app, icon, language files and Google client are inside" '[[ -z "$(find "$APP" -type f | grep -vE "/(MacOS/Zefi|Info.plist|Zefi.icns|ZefiOAuthClient.json|_CodeSignature/CodeResources|Resources/[A-Za-z_-]+\.lproj/Localizable\.strings(dict)?)$")" ]]'
check "K8 English and every language in Localization are inside" '[[ "$(plist CFBundleDevelopmentRegion)" == en ]] && ( for f in Localization/*.lproj/*; do cmp -s "$f" "$APP/Contents/Resources/${f#Localization/}" || exit 1; done )'
if [[ -f "$APP/Contents/Resources/ZefiOAuthClient.json" ]]; then
    check "K6 the Google client holds only its ID and secret, never a user token" 'python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); assert set(d)=={\"installed\"} and set(d[\"installed\"])=={\"client_id\",\"client_secret\"}" "$APP/Contents/Resources/ZefiOAuthClient.json"'
else echo "NOTE: this build has no Google client, so people must import one"; fi
check "K7 the source folder holds no credentials" '[[ -z "$(find . -path ./.build-cache -prune -o -path ./Zefi.app -prune -o -type f \( -iname "*client_secret*" -o -iname "*token*.json" -o -iname "*credentials*.json" \) -print)" ]] && ! grep -rqE "GOCSPX-|ya29\." Sources Tests/*.swift Tests/Window *.md'
exit $status
