#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="WattBar"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
PLIST_PATH="$ROOT_DIR/Resources/Info.plist"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH")"
ZIP_PATH="$BUILD_DIR/$APP_NAME-$VERSION.zip"
DMG_PATH="$BUILD_DIR/$APP_NAME-$VERSION.dmg"

# Optional environment variables for distribution:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE="wattbar-notary"   (created via `xcrun notarytool store-credentials`)
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

SIGN_IDENTITY="$SIGN_IDENTITY" "$ROOT_DIR/scripts/build-app.sh"

echo "Creating $ZIP_PATH..."
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

if [[ -n "$NOTARY_PROFILE" ]]; then
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "error: NOTARY_PROFILE requires a Developer ID SIGN_IDENTITY (cannot notarize ad-hoc builds)." >&2
    exit 1
  fi
  echo "Submitting $ZIP_PATH for Apple notarization (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "Stapling notarization ticket to $APP_BUNDLE..."
  xcrun stapler staple "$APP_BUNDLE"
  # Re-create ZIP with stapled app bundle
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

echo "Creating $DMG_PATH..."
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wattbar-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

cp -R "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"
hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

if [[ "$SIGN_IDENTITY" != "-" ]]; then
  echo "Signing $DMG_PATH..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
  if [[ -n "$NOTARY_PROFILE" ]]; then
    echo "Notarizing and stapling $DMG_PATH..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
  fi
fi

echo "Release artifacts ready:"
ls -lh "$ZIP_PATH" "$DMG_PATH"
