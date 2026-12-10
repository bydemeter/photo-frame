#!/bin/bash
# Builds "Photo Frame.app" (universal: Apple silicon + Intel, macOS 14+) and "Photo Frame.dmg".
#
#   ./build.sh              build the app and the DMG installer
#   ./build.sh --install    ...and install it to /Applications and relaunch it
#   ./build.sh --icloud     ...and copy app, DMG and source to iCloud Drive/Photo Frame
#
# Needs the Xcode command line tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=0; ICLOUD_SYNC=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --icloud)  ICLOUD_SYNC=1 ;;
    *) echo "unknown option: $arg" >&2; exit 1 ;;
  esac
done

APP="Photo Frame.app"
DMG="Photo Frame.dmg"
VERSION="1.0"
MIN_MACOS="14.0"
BUNDLE_ID="app.photoframe.desktop"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# app icon (drawn in code by makeicon.swift; regenerated only if missing)
if [ ! -f AppIcon.icns ]; then
  swiftc -swift-version 5 makeicon.swift -o "$WORK/makeicon"
  "$WORK/makeicon" AppIcon.iconset && iconutil -c icns AppIcon.iconset -o AppIcon.icns
fi

# compile for both architectures and merge
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos$MIN_MACOS" main.swift -o "$WORK/PhotoFrame-$arch" 2>&1 \
    | { grep -v "deprecated" || true; }
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$WORK/PhotoFrame-arm64" "$WORK/PhotoFrame-x86_64" -output "$APP/Contents/MacOS/PhotoFrame"
cp AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Photo Frame</string>
<key>CFBundleDisplayName</key><string>Photo Frame</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>PhotoFrame</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
<key>NSPhotoLibraryUsageDescription</key><string>Photo Frame shows photos from your library on your desktop. It only changes your library when you favorite or delete a photo yourself.</string>
<key>NSAppleEventsUsageDescription</key><string>Photo Frame opens Photos at the photo on your frame when you choose Show in Photos.</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
# ad-hoc signature with a fixed designated requirement, so macOS keeps the Photos permission across rebuilds
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP" 2>/dev/null
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/PhotoFrame"), macOS $MIN_MACOS+)"

# DMG installer: the app + a shortcut to /Applications
mkdir -p "$WORK/dmg"
cp -R "$APP" "$WORK/dmg/"
ln -s /Applications "$WORK/dmg/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Photo Frame" -srcfolder "$WORK/dmg" -ov -format UDZO "$DMG"
echo "Built $DMG"

if [ "$INSTALL" = 1 ]; then
  pkill -x PhotoFrame 2>/dev/null || true
  sleep 0.5
  rm -rf "/Applications/$APP"
  cp -R "$APP" /Applications/
  touch "/Applications/$APP"
  open "/Applications/$APP"
  echo "Installed to /Applications and relaunched"
fi

if [ "$ICLOUD_SYNC" = 1 ]; then
  ICLOUD="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Photo Frame"
  mkdir -p "$ICLOUD/Source"
  rm -rf "${ICLOUD:?}/$APP"
  cp -R "$APP" "$ICLOUD/"
  cp "$DMG" "$ICLOUD/"
  cp main.swift makeicon.swift build.sh AppIcon.icns README.md LICENSE "$ICLOUD/Source/" 2>/dev/null || true
  cat > "$ICLOUD/README.txt" <<TXT
Photo Frame - a minimalist desktop photo frame for macOS

INSTALL
  Open "Photo Frame.dmg" and drag Photo Frame onto Applications.
  First launch: right-click the app > Open (it's not signed with a developer certificate).
  Then right-click the frame > Photo Source.

REBUILD FROM SOURCE
  Needs Xcode command line tools. Run Source/build.sh

Updated: $(date '+%Y-%m-%d %H:%M')
TXT
  echo "iCloud copy updated: $ICLOUD"
fi
