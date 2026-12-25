#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build-cache
swiftc -module-cache-path "$PWD/.build-cache" -target arm64-apple-macos14.0 -swift-version 5 -parse-as-library Sources/Drive.swift Sources/Downloads.swift Sources/Upload.swift Sources/Browser.swift Sources/Preview.swift Sources/MediaFacts.swift Sources/Move.swift Sources/Local.swift Sources/Share.swift Tests/*.swift -o .build-cache/transfer-tests
.build-cache/transfer-tests
Tests/build-config.sh
