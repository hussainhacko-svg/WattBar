#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="WattBar"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_SRC="$ROOT_DIR/Resources/AppIcon.icns"

# Optional Developer ID signing identity, e.g.:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build-app.sh
# Defaults to ad-hoc signing ("-") for local use.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

if [[ ! -f "$ICON_SRC" ]]; then
  echo "Generating missing AppIcon.icns..."
  swift "$ROOT_DIR/scripts/generate-icon.swift"
fi

echo "Building $APP_NAME (release, size-optimized)..."
swift build \
  --package-path "$ROOT_DIR" \
  -c release \
  -Xswiftc -Osize

BIN_PATH="$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)/$APP_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
strip -x "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ICON_SRC" "$RESOURCES_DIR/AppIcon.icns"

if command -v codesign >/dev/null 2>&1; then
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Signing $APP_BUNDLE (ad-hoc)..."
    codesign --force --deep --sign - "$APP_BUNDLE"
  else
    echo "Signing $APP_BUNDLE with identity: $SIGN_IDENTITY..."
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  fi
  codesign --verify --deep --strict "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE"
ls -lh "$MACOS_DIR/$APP_NAME" "$RESOURCES_DIR/AppIcon.icns"
