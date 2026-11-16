#!/bin/bash
# Builds HDRWindow.app in the repository root: a menu bar app that shows one
# other app's window through the SDR-to-HDR engine. Assembled from
# .build/release and signed ad hoc (no network, no install). macOS asks for
# Screen Recording permission once; the signature names the bundle ID, so
# the permission survives rebuilds.
#
# Usage: scripts/make-hdrwindow-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
export TMPDIR="$ROOT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-module-cache"
mkdir -p "$TMPDIR"
swift build -c release --product HDRWindow \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null

APP="$ROOT/HDRWindow.app"
STAGE="$ROOT/.build/HDRWindow.app.staging"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp .build/release/HDRWindow "$STAGE/Contents/MacOS/HDRWindow"
# SwiftPM resource bundles (Metal shaders) are looked up in Contents/Resources.
for bundle in .build/release/*.bundle; do
  cp -R "$bundle" "$STAGE/Contents/Resources/"
done
VERSION=$(git describe --always --dirty 2>/dev/null || echo dev)
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>HDRWindow</string>
  <key>CFBundleIdentifier</key><string>local.sdr2hdr.HDRWindow</string>
  <key>CFBundleName</key><string>HDRWindow</string>
  <key>CFBundleDisplayName</key><string>HDRWindow</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint "$STAGE/Contents/Info.plist" >/dev/null
# An ad hoc signature's default identity is the binary's hash (cdhash), so
# macOS took every rebuild for a new app and asked for Screen Recording again.
# This identity is the bundle ID, the same across rebuilds, so a permission
# granted once is kept. (The resource bundles hold no code.)
codesign --force --sign - -r='designated => identifier "local.sdr2hdr.HDRWindow"' "$STAGE" 2>/dev/null
codesign --verify --deep "$STAGE"
rm -rf "$APP"
mv "$STAGE" "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
echo "built $APP ($VERSION)"
