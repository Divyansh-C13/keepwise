#!/bin/zsh
# Assembles Keepwise.app from already-built binaries and ad-hoc signs it.
# Usage: make-app-bundle.sh <binary-dir> <output.app> [version] [--with-models]
#   --with-models copies ./models/*.mlpackage into the app. Only for your own copy: the InsightFace
#   face models are licensed for non-commercial research use and must never be in a public download.
set -euo pipefail
ROOT="${0:A:h}/.."; ROOT="${ROOT:A}"
BIN="${1:?binary dir}"; APP="${2:?output .app}"; VERSION="${3:-0.0.0}"; MODELS_FLAG="${4:-}"
BUILD=$(date -u +%Y%m%d%H%M)
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN/KeepwiseApp" "$APP/Contents/MacOS/KeepwiseApp"
cp "$BIN/keepwise" "$BIN/keepwise-mcp" "$APP/Contents/Helpers/"

# Icon
ICON_DIR=$ROOT/build/icon.iconset
if [[ ! -f $ROOT/build/AppIcon.icns ]]; then
  mkdir -p "$ICON_DIR"
  swift "$ROOT/scripts/make-icon.swift" "$ROOT/build/icon-1024.png"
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Folder</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.volume</string></array>
  </dict></array>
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

if [[ "$MODELS_FLAG" == "--with-models" ]]; then
  mkdir -p "$APP/Contents/Resources/models"
  for m in "$ROOT"/models/*.mlpackage(N) "$ROOT"/models/*.mlmodelc(N); do
    cp -R "$m" "$APP/Contents/Resources/models/"
  done
fi

codesign --force --deep --sign - "$APP"
