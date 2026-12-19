#!/bin/zsh
# Builds the downloadable Keepwise.zip: a universal (Apple Silicon + Intel), ad-hoc signed app
# with the keepwise and keepwise-mcp tools inside. Face models are never included.
# Usage: scripts/build-release.sh <version>      e.g. scripts/build-release.sh 0.1.0
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
VERSION="${1:?usage: build-release.sh <version>}"
DIST=$ROOT/dist
UNIVERSAL=$ROOT/.build/universal
rm -rf "$DIST" "$UNIVERSAL"; mkdir -p "$DIST" "$UNIVERSAL"

for arch in arm64 x86_64; do
  swift build -c release --arch "$arch"
done
for product in KeepwiseApp keepwise keepwise-mcp; do
  lipo -create \
    "$ROOT/.build/arm64-apple-macosx/release/$product" \
    "$ROOT/.build/x86_64-apple-macosx/release/$product" \
    -output "$UNIVERSAL/$product"
done

APP=$DIST/Keepwise.app
"$ROOT/scripts/make-app-bundle.sh" "$UNIVERSAL" "$APP" "$VERSION"
[[ -d "$APP/Contents/Resources/models" ]] && { echo "face models must not be in a public build" >&2; exit 1; }
lipo -archs "$APP/Contents/MacOS/KeepwiseApp"
codesign --verify --deep --strict "$APP"

# Check the tools start, on a throwaway library.
SMOKE=$(mktemp -d)
trap 'rm -rf "$SMOKE"' EXIT
HOME="$SMOKE" CFFIXED_USER_HOME="$SMOKE" KEEPWISE_DB="$SMOKE/smoke.sqlite" "$APP/Contents/Helpers/keepwise" stats >/dev/null

(cd "$DIST" && ditto -c -k --sequesterRsrc --keepParent Keepwise.app Keepwise.zip)
rm -rf "$APP"
(cd "$DIST" && shasum -a 256 Keepwise.zip > Keepwise.zip.sha256)
ls -l "$DIST"
