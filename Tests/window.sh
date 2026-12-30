#!/bin/bash
# Opens the real window with a simulated Google, presses its buttons in dark and light, and saves pictures to .build-cache/window.
# A test window appears on screen for a few minutes. It does not use your Keychain, queue or Google account.
# LANGUAGE=es ./Tests/window.sh shows the screens in another language. The checks find buttons by their English names, so only an English run can pass.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/.build-cache/window"; mkdir -p "$OUT"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
swiftc -module-cache-path "$PWD/.build-cache" -target "$(uname -m)-apple-macos14.0" -swift-version 5 -parse-as-library $(ls Sources/*.swift | grep -v ZefiApp.swift) Tests/Samples.swift Tests/Window/*.swift -o "$OUT/window-tests"
rm -rf "$OUT"/*.lproj && cp -R Localization/*.lproj "$OUT/"
status=0
for look in ${1:-dark light}; do OUT="$OUT" WORK="$WORK" LOOK="$look" "$OUT/window-tests" -ApplePersistenceIgnoreState YES -AppleLanguages "(${LANGUAGE:-en})" 2>"$OUT/errors-$look.log" || status=1; done
exit $status
