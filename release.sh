#!/bin/bash
# Package the exact committed tree. Publishing requires an explicit --publish.
set -euo pipefail
cd "$(dirname "$0")"
mode="${1:-}"
if [[ $# -gt 1 || ( -n "$mode" && "$mode" != "--publish" ) ]]; then
    echo "Usage: ./release.sh [--publish]" >&2
    exit 2
fi
commit="$(git rev-parse --verify HEAD)"
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
    echo "Commit or stash local changes before preparing a release." >&2
    exit 1
fi
out="$PWD/build/releases"
mkdir -p "$out"
scratch="$(mktemp -d "$out/work.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/source" "$scratch/unpacked"
git archive "$commit" | tar -x -C "$scratch/source"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$scratch/source/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected a three-part app version." >&2; exit 1; }
tag="v$version"
notes="$scratch/source/releases/$tag.md"
archive="DevSweep-$version-macOS-universal.zip"
check_publication() {
    local remote_sha
    remote_sha="$(gh api "repos/$repo/commits/main" --jq .sha)"
    [[ "$remote_sha" == "$commit" ]] || { echo "Remote main differs from the release commit." >&2; exit 1; }
    [[ -z "$(git ls-remote origin "refs/tags/$tag")" ]] || { echo "$tag already exists." >&2; exit 1; }
}
if [[ "$mode" == "--publish" ]]; then
    [[ -s "$notes" ]] || { echo "Missing release notes for $tag." >&2; exit 1; }
    repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
    check_publication
fi
(
    cd "$scratch/source"
    export BUILD_DIR="$scratch/products"
    ./test.sh
    ./build.sh --universal
    cd "$BUILD_DIR"
    /usr/bin/ditto -c -k --norsrc --keepParent 'Dev Sweep.app' "$scratch/$archive"
)
(
    cd "$scratch"
    /usr/bin/ditto -x -k "$archive" unpacked
    /usr/bin/codesign --verify --strict --all-architectures "unpacked/Dev Sweep.app"
    cmp "products/Dev Sweep.app/Contents/MacOS/DevSweep" "unpacked/Dev Sweep.app/Contents/MacOS/DevSweep"
    /usr/bin/shasum -a 256 "$archive" > "$archive.sha256"
    /usr/bin/shasum -a 256 -c "$archive.sha256"
)
mv "$scratch/$archive" "$scratch/$archive.sha256" "$out/"
printf 'Packaged %s from %s\n' "$out/$archive" "$commit"
if [[ "$mode" == "--publish" ]]; then
    check_publication
    gh release create "$tag" "$out/$archive" "$out/$archive.sha256" --repo "$repo" \
        --target "$commit" --title "Dev Sweep $version" --notes-file "$notes"
fi
