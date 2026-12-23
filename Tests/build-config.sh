#!/bin/bash
# A rejected OAuth client file must fail before the existing app is changed.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
cp build.sh "$work/"
mkdir -p "$work/Zefi.app/Contents/Resources"
echo previous > "$work/Zefi.app/Contents/Resources/ZefiOAuthClient.json"
echo '{"web":{"client_id":"test.apps.googleusercontent.com","client_secret":"test"}}' > "$work/web.json"
echo '[]' > "$work/list.json"
echo '{broken' > "$work/broken.json"
for name in web list broken missing; do
    if ZEFI_OAUTH_CLIENT_JSON="$work/$name.json" "$work/build.sh" >"$work/log" 2>&1; then echo "FAIL: $name.json accepted"; exit 1; fi
    if grep -q Traceback "$work/log" || ! grep -qi "client" "$work/log"; then echo "FAIL: $name.json has no clear error"; exit 1; fi
    [[ "$(find "$work/Zefi.app" -type f)" == "$work/Zefi.app/Contents/Resources/ZefiOAuthClient.json" && "$(cat "$work/Zefi.app/Contents/Resources/ZefiOAuthClient.json")" == previous ]] || { echo "FAIL: $name.json changed the app"; exit 1; }
done
echo "PASS: rejected OAuth client files leave the existing app unchanged"
