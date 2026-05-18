#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="VPNGateOneClick"
APP_BUNDLE="$SCRIPT_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ROOT_PYTHON_ENGINE="$SCRIPT_DIR/../vpngate_connect.py"
LOCAL_PYTHON_ENGINE="$SCRIPT_DIR/Resources/vpngate_connect.py"
BIN_DIR="$(swift build --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

CLANG_MODULE_CACHE_PATH="$SCRIPT_DIR/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$SCRIPT_DIR/.build/ModuleCache" \
swift build

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$SCRIPT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cp "$ROOT_PYTHON_ENGINE" "$LOCAL_PYTHON_ENGINE"

rm -rf "$RESOURCES_DIR"/*
cp "$ROOT_PYTHON_ENGINE" "$RESOURCES_DIR/vpngate_connect.py"

if [[ -d "$SCRIPT_DIR/Resources/openvpn" ]]; then
  cp -R "$SCRIPT_DIR/Resources/openvpn" "$RESOURCES_DIR/openvpn"
fi

if [[ -f "$SCRIPT_DIR/Resources/openvpn-placeholder.txt" ]]; then
  cp "$SCRIPT_DIR/Resources/openvpn-placeholder.txt" "$RESOURCES_DIR/openvpn-placeholder.txt"
fi

echo "Created app bundle: $APP_BUNDLE"
echo "Launch with: open \"$APP_BUNDLE\""
