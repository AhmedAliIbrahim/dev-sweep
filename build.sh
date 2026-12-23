#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
build="${BUILD_DIR:-$PWD/build}"
mkdir -p "$build"
build="$(cd "$build" && pwd)"
app="$build/Dev Sweep.app"
cache="$build/SwiftCache"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$cache"
cp Info.plist "$app/Contents/Info.plist"
sources=(Storage.swift SystemCleanup.swift DeveloperStorage.swift Ollama.swift Docker.swift DockerStorage.swift Scan.swift App.swift)
target="$app/Contents/MacOS/DevSweep"
compile_slice() {
    /usr/bin/swiftc -module-cache-path "$cache" -O -target "$1-apple-macosx13.0" \
        -module-name DevSweep "${sources[@]}" -o "$2"
}
case "${1:-}" in
    --universal)
        compile_slice arm64 "$build/DevSweep-arm64"
        compile_slice x86_64 "$build/DevSweep-x86_64"
        /usr/bin/lipo -create "$build/DevSweep-arm64" "$build/DevSweep-x86_64" -output "$target"
        case "$(/usr/bin/lipo -archs "$target")" in
            "arm64 x86_64"|"x86_64 arm64") ;;
            *) echo "The universal binary is missing an architecture." >&2; exit 1 ;;
        esac
        ;;
    "") compile_slice "$(uname -m)" "$target" ;;
    *) echo "Usage: ./build.sh [--universal]" >&2; exit 2 ;;
esac
/usr/bin/swiftc -module-cache-path "$cache" Tools/Icon.swift -o "$build/draw-icon"
"$build/draw-icon" "$build/DevSweep.iconset"
/usr/bin/iconutil -c icns "$build/DevSweep.iconset" -o "$app/Contents/Resources/DevSweep.icns"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict --all-architectures "$app"
printf 'Ready at %s\n' "$app"
