#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="VPNGateOneClick"
VERSION="$(tr -d '[:space:]' < "$SCRIPT_DIR/VERSION")"
DIST_DIR="$SCRIPT_DIR/dist"
PKG_ROOT="$DIST_DIR/pkgroot"
APP_BUNDLE="$SCRIPT_DIR/${APP_NAME}.app"
PKG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.pkg"
DEPENDENCY_SCRIPT="$SCRIPT_DIR/install_dependencies.sh"

./build_app.sh

if [[ -e "$PKG_ROOT" ]]; then
  chmod -R u+w "$PKG_ROOT" 2>/dev/null || true
  if ! rm -rf "$PKG_ROOT" 2>/dev/null; then
    mv "$PKG_ROOT" "$DIST_DIR/pkgroot-stale-$(date +%Y%m%d_%H%M%S)"
  fi
fi
rm -f "$PKG_PATH"
mkdir -p "$PKG_ROOT" "$DIST_DIR"
cp -R "$APP_BUNDLE" "$PKG_ROOT/$APP_NAME.app"
cp "$DEPENDENCY_SCRIPT" "$DIST_DIR/install_dependencies.sh"
chmod +x "$DIST_DIR/install_dependencies.sh"
cp "$SCRIPT_DIR/README_APP.md" "$DIST_DIR/README_APP.md"
cp "$SCRIPT_DIR/INSTALL.md" "$DIST_DIR/INSTALL.md"
cp "$SCRIPT_DIR/INSTALL_JA.txt" "$DIST_DIR/INSTALL_JA.txt"

pkgbuild \
  --root "$PKG_ROOT" \
  --identifier "local.azumakobo.${APP_NAME}" \
  --version "$VERSION" \
  --install-location "/Applications" \
  "$PKG_PATH"

echo "Created pkg: $PKG_PATH"
