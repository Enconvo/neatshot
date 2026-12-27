#!/bin/zsh
set -eu

if (( $# > 1 )) || [[ -n "${1:-}" && "${1:-}" != "--unsigned" ]]; then
    echo "Usage: build-debug.sh [--unsigned]" >&2
    exit 2
fi

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$PROJECT_DIR/scripts/observability.zsh"
source "$PROJECT_DIR/scripts/share-server.zsh"
zsh "$PROJECT_DIR/scripts/build-observability.sh" "$(uname -m)"
OUTPUT_DIR="$PROJECT_DIR/build/Debug"
APP_BUNDLE="$OUTPUT_DIR/NeatShot.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :BuildConfiguration string Debug' "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :BuildHost string $(hostname)" "$APP_BUNDLE/Contents/Info.plist"
configure_share_server "$APP_BUNDLE/Contents/Info.plist"

zsh "$PROJECT_DIR/scripts/build-icon.sh" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
zsh "$PROJECT_DIR/scripts/build-assets.sh" "$APP_BUNDLE/Contents/Resources"
cp -R "$PROJECT_DIR"/Resources/Localization/*.lproj "$APP_BUNDLE/Contents/Resources/"

swiftc -Onone -g -D DEBUG -module-name ENShot \
    "${OBSERVABILITY_FLAGS[@]}" -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -sdk "$(xcrun --show-sdk-path --sdk macosx)" -target "$(uname -m)-apple-macosx14.0" \
    -framework Cocoa -framework Carbon -framework CoreImage \
    -framework ScreenCaptureKit -framework Vision -framework ServiceManagement \
    -I "$PROJECT_DIR/Vendor/libcaesium/include" -L "$PROJECT_DIR/Vendor/libcaesium/lib" -Xlinker -dead_strip \
    "$PROJECT_DIR"/Sources/*.swift "$PROJECT_DIR"/Packages/NeatShotKit/Sources/NeatShotKit/*.swift -o "$APP_BUNDLE/Contents/MacOS/NeatShot"
# swiftc has already generated this dSYM while its temporary object files exist.
rm -rf "$OUTPUT_DIR/NeatShot.app.dSYM"
mv "$APP_BUNDLE/Contents/MacOS/NeatShot.dSYM" "$OUTPUT_DIR/NeatShot.app.dSYM"
embed_observability "$APP_BUNDLE"
ditto "$OBSERVABILITY_DIR/libNeatShotTelemetry.dylib.dSYM" "$OUTPUT_DIR/libNeatShotTelemetry.dylib.dSYM"
if [[ "${1:-}" == "--unsigned" ]]; then
    ZIP_NAME="NeatShot-Debug-unsigned.zip"
    echo "Unsigned intermediate: sign on the installation host before use."
else
    zsh "$PROJECT_DIR/scripts/sign-app.sh" "$APP_BUNDLE" "$PROJECT_DIR/Resources/Debug.entitlements"
    ZIP_NAME="NeatShot-Debug.zip"
fi
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$OUTPUT_DIR/$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$OUTPUT_DIR/NeatShot.app.dSYM" "$OUTPUT_DIR/NeatShot-Debug-dSYM.zip"
ditto -c -k --sequesterRsrc --keepParent "$OUTPUT_DIR/libNeatShotTelemetry.dylib.dSYM" "$OUTPUT_DIR/NeatShot-Telemetry-dSYM.zip"
echo "Debug app: $APP_BUNDLE"
