#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT/.build"

echo "==> Building OOBrief ($CONFIG)..."
swift build --package-path "$ROOT" -c "$CONFIG" --disable-sandbox

echo "==> Ensuring MLX Metal library (mlx.metallib)..."
(
  if ! xcrun -sdk macosx metal --version >/dev/null 2>&1; then
    METAL_TC_ID="$(xcodebuild -showComponent MetalToolchain 2>/dev/null | awk -F': ' '/Toolchain Identifier:/ {print $2}' | tr -d '\r' || true)"
    if [[ -n "$METAL_TC_ID" ]]; then
      export TOOLCHAINS="$METAL_TC_ID"
    fi
  fi
  if xcrun -sdk macosx metal --version >/dev/null 2>&1; then
    BUILD_DIR="$BUILD_DIR" "$BUILD_DIR/checkouts/speech-swift/scripts/build_mlx_metallib.sh" "$CONFIG"
  elif [[ -f "$BUILD_DIR/$CONFIG/mlx.metallib" ]]; then
    echo "Reusing existing $BUILD_DIR/$CONFIG/mlx.metallib"
  else
    BUILD_DIR="$BUILD_DIR" "$BUILD_DIR/checkouts/speech-swift/scripts/build_mlx_metallib.sh" "$CONFIG"
  fi
)

BIN_DIR="$BUILD_DIR/$CONFIG"
if [[ ! -f "$BIN_DIR/OOBrief" ]]; then
  BIN_DIR="$(find "$BUILD_DIR" -maxdepth 3 -type d -path "*/$CONFIG" | head -n 1)"
fi

APP_DIR="$ROOT/dist/OOBrief.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

rm -rf "$APP_DIR" "$ROOT/dist/YapLite.app"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
fi
cp "$BIN_DIR/OOBrief" "$MACOS_DIR/OOBrief"
chmod +x "$MACOS_DIR/OOBrief"

if [[ -f "$BIN_DIR/mlx.metallib" ]]; then
  cp "$BIN_DIR/mlx.metallib" "$MACOS_DIR/mlx.metallib"
fi

# Copy any SwiftPM resource bundles (trailing slash traverses .build/release symlink)
find "$BIN_DIR/" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$RES_DIR/" \;

SIGN_IDENTITY="${DEVELOPER_ID:-"-"}"
ENTITLEMENTS="$ROOT/Resources/YapLite.entitlements"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "==> Ad-hoc signing OOBrief.app..."
  codesign --force --deep --entitlements "$ENTITLEMENTS" --sign - "$APP_DIR"
else
  echo "==> Signing OOBrief.app with Developer ID ($SIGN_IDENTITY) + Hardened Runtime..."
  if [[ -f "$MACOS_DIR/mlx.metallib" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$MACOS_DIR/mlx.metallib"
  fi
  find "$RES_DIR" -maxdepth 1 -name "*.bundle" -exec codesign --force --timestamp --sign "$SIGN_IDENTITY" {} \;
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_DIR"
fi

echo "==> Built successfully: $APP_DIR"
