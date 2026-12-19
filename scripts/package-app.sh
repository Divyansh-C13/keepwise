#!/bin/zsh
# Builds release binaries and assembles Keepwise.app (ad-hoc signed) into ~/Applications.
# Also refreshes ~/Keepwise/bin/{keepwise,keepwise-mcp} (the MCP server Claude uses).
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
swift build -c release
BIN=$ROOT/.build/release
APP=$ROOT/build/Keepwise.app
# Your own copy includes any face models you converted into ./models (never published).
"$ROOT/scripts/make-app-bundle.sh" "$BIN" "$APP" "$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || echo 0.0.0)-local" --with-models
mkdir -p ~/Applications
rm -rf ~/Applications/Keepwise.app && cp -R "$APP" ~/Applications/
# Replace, never overwrite in place: macOS caches a binary's code signature by file, and a new binary
# copied over an old one gets killed at launch (exit 137). Copy to a temp name, then rename over.
mkdir -p "$ROOT/bin"
for b in keepwise keepwise-mcp; do
  cp "$BIN/$b" "$ROOT/bin/.$b.new" && mv -f "$ROOT/bin/.$b.new" "$ROOT/bin/$b"
done
# Older MCP / script setups call the pre-rename names: keep them working.
ln -sfn keepwise "$ROOT/bin/photosense"
ln -sfn keepwise-mcp "$ROOT/bin/photosense-mcp"
# Check both actually start against an isolated disposable database (never touches user data).
SMOKE_DIR=$(mktemp -d /tmp/keepwise-pkg-smoke.XXXXXX)
trap 'rm -rf "$SMOKE_DIR"' EXIT
HOME="$SMOKE_DIR" CFFIXED_USER_HOME="$SMOKE_DIR" KEEPWISE_DB="$SMOKE_DIR/smoke.sqlite" "$ROOT/bin/keepwise" stats >/dev/null 2>&1 || { echo "bin/keepwise failed to start" >&2; exit 1; }
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}' \
  | HOME="$SMOKE_DIR" CFFIXED_USER_HOME="$SMOKE_DIR" KEEPWISE_DB="$SMOKE_DIR/smoke.sqlite" "$ROOT/bin/keepwise-mcp" 2>/dev/null | grep -q '"result"' \
  || { echo "bin/keepwise-mcp failed to start" >&2; exit 1; }
# Also ensure Application Support has any missing models for standalone CLI/MCP usage.
SUPPORT="$HOME/Library/Application Support/Keepwise"
# A library from before the rename (PhotoSense) stays where it is until a Keepwise library exists.
if [[ ! -f "$SUPPORT/keepwise.sqlite" && -f "$HOME/Library/Application Support/PhotoSense/photosense.sqlite" ]]; then
  SUPPORT="$HOME/Library/Application Support/PhotoSense"
fi
MODELS="$SUPPORT/models"
mkdir -p "$MODELS"
for m in "$ROOT"/models/*.mlpackage(N) "$ROOT"/models/*.mlmodelc(N); do
  [ -e "$m" ] || continue
  [ -e "$MODELS/$(basename "$m")" ] || cp -R "$m" "$MODELS/"
done
echo "Installed ~/Applications/Keepwise.app"
