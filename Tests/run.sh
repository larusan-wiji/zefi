#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build-cache
swiftc -module-cache-path "$PWD/.build-cache" -target "$(uname -m)-apple-macos14.0" -swift-version 5 -parse-as-library Sources/Drive.swift Sources/Downloads.swift Sources/Upload.swift Sources/Browser.swift Sources/Preview.swift Sources/MediaFacts.swift Sources/Move.swift Sources/Local.swift Sources/Share.swift Tests/*.swift -o .build-cache/transfer-tests
# The English language files sit beside the tests, as they do in the app, so messages read as people see them.
rm -rf .build-cache/*.lproj && cp -R Localization/en.lproj .build-cache/
.build-cache/transfer-tests -AppleLanguages '(en)'
Tests/strings.sh
Tests/build-config.sh
