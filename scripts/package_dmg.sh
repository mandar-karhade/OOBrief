#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT/dist/OOBrief.app"

if [[ ! -d "$APP_DIR" ]]; then
  bash "$ROOT/scripts/package_app.sh" release
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_DIR/Contents/Info.plist")"
DMG_NAME="OOBrief-${VERSION}-arm64.dmg"
DMG_PATH="$ROOT/dist/$DMG_NAME"
STAGE_DIR="$(mktemp -d /tmp/oobrief-dmg.XXXXXX)"

cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

echo "==> Staging OOBrief.app + Applications shortcut..."
cp -R "$APP_DIR" "$STAGE_DIR/OOBrief.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_PATH" "$ROOT"/dist/YapLite-*.dmg "$ROOT"/dist/YapLite-*.sha256

echo "==> Creating compressed disk image: $DMG_PATH..."
hdiutil create \
  -volname "OO Brief" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "==> Signing DMG with $DEVELOPER_ID..."
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG_PATH"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> Submitting $DMG_NAME to Apple Notary Service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "==> Stapling notarization ticket to $DMG_NAME..."
  xcrun stapler staple "$DMG_PATH"
fi

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "$SHA256  $DMG_NAME" > "$DMG_PATH.sha256"

echo "==> Built release DMG: $DMG_PATH"
echo "==> SHA-256: $SHA256"
