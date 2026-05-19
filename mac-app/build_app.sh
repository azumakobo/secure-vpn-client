#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="VPNGateOneClick"
VERSION="$(tr -d '[:space:]' < "$SCRIPT_DIR/VERSION")"
APP_BUNDLE="$SCRIPT_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_PNG="$SCRIPT_DIR/Resources/AppIcon.png"
ICONSET_DIR="$SCRIPT_DIR/.build/AppIcon.iconset"
ICON_ICNS="$SCRIPT_DIR/Resources/AppIcon.icns"
ROOT_PYTHON_ENGINE="$SCRIPT_DIR/../vpngate_connect.py"
LOCAL_PYTHON_ENGINE="$SCRIPT_DIR/Resources/vpngate_connect.py"
PLIST_TEMPLATE="$SCRIPT_DIR/Info.plist"
PLIST_OUTPUT="$CONTENTS_DIR/Info.plist"

CLANG_MODULE_CACHE_PATH="$SCRIPT_DIR/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$SCRIPT_DIR/.build/ModuleCache" \
swift build

BIN_DIR="$(CLANG_MODULE_CACHE_PATH="$SCRIPT_DIR/.build/ModuleCache" SWIFTPM_MODULECACHE_OVERRIDE="$SCRIPT_DIR/.build/ModuleCache" swift build --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

swift "$SCRIPT_DIR/scripts/generate_app_icon.swift" "$ICON_PNG"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

sips -z 16 16 "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32 "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64 "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256 "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512 "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$ICON_PNG" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
cp "$ICON_PNG" "$ICONSET_DIR/icon_512x512@2x.png"
iconutil -c icns "$ICONSET_DIR" -o "$ICON_ICNS"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$PLIST_TEMPLATE" "$PLIST_OUTPUT"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST_OUTPUT"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$PLIST_OUTPUT"
/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$PLIST_OUTPUT"
cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cp "$ROOT_PYTHON_ENGINE" "$LOCAL_PYTHON_ENGINE"

cp "$ROOT_PYTHON_ENGINE" "$RESOURCES_DIR/vpngate_connect.py"
cp "$ICON_ICNS" "$RESOURCES_DIR/AppIcon.icns"

if [[ -d "$SCRIPT_DIR/Resources/openvpn" ]]; then
  cp -R "$SCRIPT_DIR/Resources/openvpn" "$RESOURCES_DIR/openvpn"
fi

if [[ -f "$SCRIPT_DIR/Resources/openvpn-placeholder.txt" ]]; then
  cp "$SCRIPT_DIR/Resources/openvpn-placeholder.txt" "$RESOURCES_DIR/openvpn-placeholder.txt"
fi

echo "Created app bundle: $APP_BUNDLE"
echo "Launch with: open \"$APP_BUNDLE\""
