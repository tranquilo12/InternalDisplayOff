#!/bin/bash
set -euo pipefail

APP_NAME="InternalDisplayOff"
BUILD_DIR="build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
MIN_MACOS="14.0"

RUN_TESTS=false
for arg in "$@"; do
    case "$arg" in
        --test) RUN_TESTS=true ;;
        *) echo "error: unknown option '$arg'" >&2; exit 1 ;;
    esac
done

if [ "$RUN_TESTS" = true ]; then
    echo "Running unit tests..."
    swift test
fi

ARCH=$(uname -m)
if [ "$ARCH" = "arm64" ]; then
    TARGET="arm64-apple-macosx${MIN_MACOS}"
else
    TARGET="x86_64-apple-macosx${MIN_MACOS}"
fi

echo "Building $APP_NAME ($TARGET)..."

rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp Resources/Info.plist "$APP_BUNDLE/Contents/"
cp Resources/AppIcon.icns "$APP_BUNDLE/Contents/Resources/"

if command -v xcrun >/dev/null 2>&1 && xcrun --find actool >/dev/null 2>&1; then
    xcrun actool Resources/Assets.xcassets \
        --compile "$APP_BUNDLE/Contents/Resources" \
        --platform macosx \
        --minimum-deployment-target "$MIN_MACOS" \
        --app-icon AppIcon \
        --output-partial-info-plist "$BUILD_DIR/assetcatalog_generated_info.plist" \
        >/dev/null 2>&1 || true
    rm -f "$BUILD_DIR/assetcatalog_generated_info.plist"
fi

SWIFT_SOURCES=()
while IFS= read -r file; do
    SWIFT_SOURCES+=("$file")
done < <(find Sources -name '*.swift' | sort)

echo "Compiling ${#SWIFT_SOURCES[@]} Swift source files..."
swiftc \
    -swift-version 6 \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME" \
    -target "$TARGET" \
    -framework Cocoa \
    -framework CoreGraphics \
    -framework SwiftUI \
    -framework Carbon \
    -framework ServiceManagement \
    -framework IOKit \
    -O \
    -whole-module-optimization \
    -parse-as-library \
    "${SWIFT_SOURCES[@]}"

# Sign with a stable local certificate so macOS Accessibility permissions persist across rebuilds.
# Override via SIGN_IDENTITY or create a local "InternalDisplayOff Dev" code signing cert in Keychain Access.
CERT="${SIGN_IDENTITY:-InternalDisplayOff Dev}"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CERT"; then
    echo "Signing with identity: $CERT"
    codesign --force --deep --sign "$CERT" "$APP_BUNDLE"
else
    echo "Note: signing identity '$CERT' not found; using ad-hoc signing."
    codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE"
