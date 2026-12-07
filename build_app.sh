#!/usr/bin/env bash
set -euo pipefail

APP_NAME="MessageExtract"
BUNDLE_ID="com.jeremy.MessageExtract"
VERSION="1.0"
MIN_MACOS="14.0"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

BUILD_DIR=".build/release"
APP_BUNDLE="$APP_NAME.app"
ICON_SRC="Sources/MessageExtract/Assets.xcassets/AppIcon.appiconset"

echo "▸ Cleaning previous bundle…"
rm -rf "$APP_BUNDLE"

echo "▸ Building release binary…"
swift build -c release

echo "▸ Assembling ${APP_BUNDLE}…"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Copy SPM-generated resource bundle if present
for bundle in "$BUILD_DIR"/*.bundle; do
  [ -d "$bundle" ] && cp -R "$bundle" "$APP_BUNDLE/Contents/Resources/"
done

echo "▸ Generating AppIcon.icns…"
ICONSET="$APP_BUNDLE/Contents/Resources/AppIcon.iconset"
mkdir -p "$ICONSET"
cp "$ICON_SRC/icon_16x16.png"     "$ICONSET/icon_16x16.png"
cp "$ICON_SRC/icon_32x32.png"     "$ICONSET/icon_16x16@2x.png"
cp "$ICON_SRC/icon_32x32.png"     "$ICONSET/icon_32x32.png"
cp "$ICON_SRC/icon_64x64.png"     "$ICONSET/icon_32x32@2x.png"
cp "$ICON_SRC/icon_128x128.png"   "$ICONSET/icon_128x128.png"
cp "$ICON_SRC/icon_256x256.png"   "$ICONSET/icon_128x128@2x.png"
cp "$ICON_SRC/icon_256x256.png"   "$ICONSET/icon_256x256.png"
cp "$ICON_SRC/icon_512x512.png"   "$ICONSET/icon_256x256@2x.png"
cp "$ICON_SRC/icon_512x512.png"   "$ICONSET/icon_512x512.png"
cp "$ICON_SRC/icon_1024x1024.png" "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

echo "▸ Writing Info.plist…"
cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>Message Extract</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>NSContactsUsageDescription</key>
    <string>Message Extract shows your contacts' names next to their phone numbers and email addresses in the conversation list.</string>
</dict>
</plist>
EOF

echo "▸ Ad-hoc signing…"
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null

echo ""
echo "✅ Built $APP_BUNDLE"
echo "   To install: mv $APP_BUNDLE /Applications/"
echo "   To run:     open $APP_BUNDLE"
