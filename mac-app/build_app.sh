#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="VPNGateOneClick"
APP_BUNDLE="$SCRIPT_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
BIN_DIR="$(swift build --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

CLANG_MODULE_CACHE_PATH="$SCRIPT_DIR/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$SCRIPT_DIR/.build/ModuleCache" \
swift build

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$SCRIPT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

rm -rf "$RESOURCES_DIR/Resources"
cp -R "$SCRIPT_DIR/Resources" "$RESOURCES_DIR/Resources"

echo "Created app bundle: $APP_BUNDLE"
echo "Launch with: open \"$APP_BUNDLE\""
