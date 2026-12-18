#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SidecarGuard"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

echo "==> Compiling $APP_NAME (release)..."
mkdir -p "$MACOS_DIR"
MODULE_CACHE_DIR="${TMPDIR:-/tmp}/sidecarguard-module-cache"
mkdir -p "$MODULE_CACHE_DIR"

swiftc \
  -O \
  -whole-module-optimization \
  -module-cache-path "$MODULE_CACHE_DIR" \
  -framework AppKit \
  -framework CoreGraphics \
  -framework ServiceManagement \
  "$ROOT_DIR/Sources/SidecarGuard/Logger.swift" \
  "$ROOT_DIR/Sources/SidecarGuard/EventGuard.swift" \
  "$ROOT_DIR/Sources/SidecarGuard/AppDelegate.swift" \
  "$ROOT_DIR/Sources/SidecarGuard/main.swift" \
  -o "$MACOS_DIR/$APP_NAME"

echo "==> Copying Info.plist..."
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

echo "==> Stripping extended attributes & ad-hoc code signing..."
xattr -cr "$APP_BUNDLE"
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done! App bundle built at:"
echo "    $APP_BUNDLE"
