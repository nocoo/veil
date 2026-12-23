#!/usr/bin/env bash
# scripts/build.sh — Build Veil.app bundle from SPM release binary
#
# Usage:
#   ./scripts/build.sh                              # ad-hoc signed bundle
#   ./scripts/build.sh --sign "Apple Development"   # signed bundle for stable TCC grants

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SIGN_IDENTITY="-"
CONFIGURATION="release"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sign)
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --debug)
            CONFIGURATION="debug"
            shift
            ;;
        *)
            echo "Unknown option: $1"
            echo "Usage: $0 [--debug] [--sign \"<identity>\"]"
            exit 1
            ;;
    esac
done

BUILD_DIR="$PROJECT_DIR/build"
OUT_DIR="$BUILD_DIR/$CONFIGURATION"
APP_BUNDLE="$OUT_DIR/Veil.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Cleaning previous bundle..."
rm -rf "$APP_BUNDLE"

echo "==> Building Veil ($CONFIGURATION) with SwiftPM..."
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
    swift build -c "$CONFIGURATION" --package-path "$PROJECT_DIR"

EXECUTABLE="$PROJECT_DIR/.build/$CONFIGURATION/Veil"
if [[ ! -f "$EXECUTABLE" ]]; then
    echo "ERROR: Built executable not found at $EXECUTABLE"
    exit 1
fi

echo "==> Assembling Veil.app..."
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$EXECUTABLE" "$MACOS_DIR/Veil"
cp "$PROJECT_DIR/Sources/Veil/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
swift "$SCRIPT_DIR/make-icon.swift" "$RESOURCES_DIR/AppIcon.icns"

ENTITLEMENTS="$PROJECT_DIR/Sources/Veil/Resources/Veil.entitlements"
echo "==> Signing Veil.app ($SIGN_IDENTITY)..."
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --identifier "ai.hexly.veil" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
else
    codesign --force --options runtime \
        --sign "$SIGN_IDENTITY" \
        --identifier "ai.hexly.veil" \
        --entitlements "$ENTITLEMENTS" \
        --timestamp \
        "$APP_BUNDLE"
fi

codesign --verify --deep --strict "$APP_BUNDLE"

APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
echo "==> Build complete: $APP_BUNDLE ($APP_SIZE)"
