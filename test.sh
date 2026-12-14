#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
build="${BUILD_DIR:-$PWD/build}"
mkdir -p "$build/SwiftCache"
/usr/bin/swiftc -module-cache-path "$build/SwiftCache" Storage.swift Docker.swift Scan.swift Tests/main.swift -o "$build/checks"
cd "$build"
./checks
