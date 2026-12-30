#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="Zefi.app"
# Supply the registered public Desktop OAuth client at build time. Never
# commit the client JSON, and never bundle account-level access/refresh tokens.
# Check it before touching the app, so a rejected file leaves the last build intact.
CLIENT_CONFIG=""
if [[ -n "${ZEFI_OAUTH_CLIENT_JSON:-}" ]]; then
    CLIENT_CONFIG="$(mktemp)"
    trap 'rm -f "$CLIENT_CONFIG"' EXIT
    python3 - "$ZEFI_OAUTH_CLIENT_JSON" "$CLIENT_CONFIG" <<'PY_CLIENT'
import json, sys
from pathlib import Path
try:
    data = json.loads(Path(sys.argv[1]).read_text())
except OSError:
    raise SystemExit("Could not read the OAuth client JSON file.")
except ValueError:
    raise SystemExit("The OAuth client file is not valid JSON.")
config = data.get("installed") if isinstance(data, dict) else None
if not isinstance(config, dict) or not str(config.get("client_id","")).endswith(".apps.googleusercontent.com") or not config.get("client_secret"):
    raise SystemExit("Expected a Google Desktop OAuth client JSON, not a Web app or user token.")
resource = {"installed": {"client_id":config["client_id"], "client_secret":config["client_secret"]}}
Path(sys.argv[2]).write_text(json.dumps(resource))
PY_CLIENT
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# One app for both kinds of Mac: build each architecture, then join them.
PARTS="$(mktemp -d)"
trap 'rm -rf "$PARTS"; [[ -z "$CLIENT_CONFIG" ]] || rm -f "$CLIENT_CONFIG"' EXIT
for arch in arm64 x86_64; do
    swiftc -module-cache-path "$PWD/.build-cache" -target "$arch-apple-macos14.0" -swift-version 5 -O -parse-as-library Sources/*.swift -o "$PARTS/Zefi-$arch" -framework SwiftUI -framework AppKit -framework Security -framework Network -framework CryptoKit
done
lipo -create "$PARTS/Zefi-arm64" "$PARTS/Zefi-x86_64" -output "$APP/Contents/MacOS/Zefi"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Zefi</string>
<key>CFBundleIdentifier</key><string>com.zefi.personal</string>
<key>CFBundleName</key><string>Zefi</string>
<key>CFBundleDisplayName</key><string>Zefi</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleVersion</key><string>4</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleIconFile</key><string>Zefi.icns</string>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>com.zefi.drive-items</string>
<key>UTTypeDescription</key><string>Zefi Drive items</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict></array>
</dict></plist>
PLIST
test -f Zefi.icns
cp Zefi.icns "$APP/Contents/Resources/Zefi.icns"
# Zefi's text in each language. English is the default.
test -f Localization/en.lproj/Localizable.strings
rm -rf "$APP/Contents/Resources/"*.lproj
cp -R Localization/*.lproj "$APP/Contents/Resources/"
if [[ -n "$CLIENT_CONFIG" ]]; then
    install -m 644 "$CLIENT_CONFIG" "$APP/Contents/Resources/ZefiOAuthClient.json"
else
    rm -f "$APP/Contents/Resources/ZefiOAuthClient.json"
fi
codesign --force --sign - "$APP" >/dev/null
