#!/bin/zsh
# Builds release binaries and assembles Keepwise.app (ad-hoc signed) into ~/Applications.
# Also refreshes ~/Keepwise/bin/{keepwise,keepwise-mcp} (the MCP server Claude uses).
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
swift build -c release
BIN=$ROOT/.build/release
APP=$ROOT/build/Keepwise.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
rm -f "$APP/Contents/MacOS/KeepwiseApp" && cp "$BIN/KeepwiseApp" "$APP/Contents/MacOS/KeepwiseApp"
mkdir -p "$APP/Contents/Helpers" && rm -f "$APP/Contents/Helpers/keepwise" "$APP/Contents/Helpers/keepwise-mcp" && cp "$BIN/keepwise" "$BIN/keepwise-mcp" "$APP/Contents/Helpers/"

# Icon
ICON_DIR=$ROOT/build/icon.iconset
if [[ ! -f $ROOT/build/AppIcon.icns ]]; then
  mkdir -p "$ICON_DIR"
  swift scripts/make-icon.swift "$ROOT/build/icon-1024.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ROOT/build/icon-1024.png" --out "$ICON_DIR/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ROOT/build/icon-1024.png" --out "$ICON_DIR/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICON_DIR" -o "$ROOT/build/AppIcon.icns"
fi
cp "$ROOT/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Keepwise</string>
  <key>CFBundleDisplayName</key><string>Keepwise</string>
  <key>CFBundleIdentifier</key><string>io.github.divyansh-c13.keepwise</string>
  <key>CFBundleExecutable</key><string>KeepwiseApp</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSLocationUsageDescription</key><string>Keepwise turns photo GPS coordinates into place names.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Keepwise reads folders you choose on your Desktop to organise photos and files.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Keepwise reads folders you choose in Documents to organise photos and files.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Keepwise reads folders you choose in Downloads to help clear screenshots, copies and old files.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Keepwise reads external drives you choose to scan, reconnect, or set aside files safely.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Keepwise reads network folders you choose to organise your library.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Keepwise reads photo folders you choose so you can review and organise your library.</string>
</dict></plist>
PLIST

# Bundle on-device face-recognition models inside Keepwise.app so the app is self-contained.
mkdir -p "$APP/Contents/Resources/models"
for m in "$ROOT"/models/*.mlpackage(N) "$ROOT"/models/*.mlmodelc(N); do
  [ -e "$m" ] || continue
  cp -R "$m" "$APP/Contents/Resources/models/"
done

codesign --force --deep --sign - "$APP"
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
