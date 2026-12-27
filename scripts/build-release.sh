#!/bin/zsh
# Compiles the unsigned universal (arm64 + x86_64) Release app into build/Release/NeatShot.app and zips it.
# Sparkle.framework is linked here but embedded and signed by sign-release.sh on the signing Mac.
# SUFeedURL is added only when FEED_URL (arg 2) or ENSHOT_FEED_URL is provided; self-builds omit it.
# ShareServer is added only when ENSHOT_SHARE_SERVER is provided; without it, link sharing stays off.
#   build-release.sh VERSION [FEED_URL]
set -eu

VERSION="${1:?Usage: build-release.sh VERSION [FEED_URL]}"
FEED_URL="${2:-${ENSHOT_FEED_URL:-}}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$PROJECT_DIR/scripts/observability.zsh"
source "$PROJECT_DIR/scripts/share-server.zsh"
zsh "$PROJECT_DIR/scripts/build-observability.sh" arm64 x86_64
OUTPUT_DIR="$PROJECT_DIR/build/Release"
APP_BUNDLE="$OUTPUT_DIR/NeatShot.app"
PLIST="$APP_BUNDLE/Contents/Info.plist"

rm -rf "$APP_BUNDLE" "$OUTPUT_DIR/NeatShot.app.dSYM" "$OUTPUT_DIR/objects"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$OUTPUT_DIR/objects"
cp "$PROJECT_DIR/Resources/Info.plist" "$PLIST"
# Sparkle compares CFBundleVersion, so it carries the full marketing version.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" "$PLIST"
if [[ -n "$FEED_URL" ]]; then
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $FEED_URL" "$PLIST"
fi
configure_share_server "$PLIST"
if [[ -n "${ENSHOT_PRODUCT_NAME:-}" ]]; then
    # Localized InfoPlist.strings may still override CFBundleDisplayName.
    /usr/libexec/PlistBuddy -c "Set :CFBundleName $ENSHOT_PRODUCT_NAME" -c "Set :CFBundleDisplayName $ENSHOT_PRODUCT_NAME" "$PLIST"
fi
zsh "$PROJECT_DIR/scripts/build-icon.sh" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
zsh "$PROJECT_DIR/scripts/build-assets.sh" "$APP_BUNDLE/Contents/Resources"
cp -R "$PROJECT_DIR"/Resources/Localization/*.lproj "$APP_BUNDLE/Contents/Resources/"

SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"
FRAMEWORKS=(
    "${OBSERVABILITY_FLAGS[@]}"
    -framework Cocoa -framework Carbon -framework CoreImage -framework ScreenCaptureKit
    -framework AVFoundation -framework AVKit -framework CoreMedia -framework Vision -framework ServiceManagement
    -F "$PROJECT_DIR/Vendor/Sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
    # libcaesium (ImageCompressor), linked statically; the module map links it and libiconv.
    -I "$PROJECT_DIR/Vendor/libcaesium/include" -L "$PROJECT_DIR/Vendor/libcaesium/lib" -Xlinker -dead_strip
)
for arch in arm64 x86_64; do
    swiftc -O -g -module-name ENShot -sdk "$SDK_PATH" -target "$arch-apple-macosx14.0" "${FRAMEWORKS[@]}" \
        "$PROJECT_DIR"/Sources/*.swift "$PROJECT_DIR"/Packages/NeatShotKit/Sources/NeatShotKit/*.swift -o "$OUTPUT_DIR/objects/NeatShot-$arch"
done
lipo -create -output "$APP_BUNDLE/Contents/MacOS/NeatShot" "$OUTPUT_DIR/objects/NeatShot-arm64" "$OUTPUT_DIR/objects/NeatShot-x86_64"
# swiftc wrote one dSYM per architecture while its object files existed; merge them into a universal one.
cp -R "$OUTPUT_DIR/objects/NeatShot-arm64.dSYM" "$OUTPUT_DIR/NeatShot.app.dSYM"
DWARF=Contents/Resources/DWARF
lipo -create -output "$OUTPUT_DIR/NeatShot.app.dSYM/$DWARF/NeatShot" \
    "$OUTPUT_DIR/objects/NeatShot-arm64.dSYM/$DWARF/NeatShot-arm64" "$OUTPUT_DIR/objects/NeatShot-x86_64.dSYM/$DWARF/NeatShot-x86_64"
rm "$OUTPUT_DIR/NeatShot.app.dSYM/$DWARF/NeatShot-arm64"
strip -S -x "$APP_BUNDLE/Contents/MacOS/NeatShot"
embed_observability "$APP_BUNDLE"
ditto "$OBSERVABILITY_DIR/libNeatShotTelemetry.dylib.dSYM" "$OUTPUT_DIR/libNeatShotTelemetry.dylib.dSYM"

ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$OUTPUT_DIR/NeatShot-Release-unsigned.zip"
ditto -c -k --sequesterRsrc --keepParent "$OUTPUT_DIR/NeatShot.app.dSYM" "$OUTPUT_DIR/NeatShot-Release-dSYM.zip"
ditto -c -k --sequesterRsrc --keepParent "$OUTPUT_DIR/libNeatShotTelemetry.dylib.dSYM" "$OUTPUT_DIR/NeatShot-Telemetry-dSYM.zip"
echo "Unsigned Release app ($(lipo -archs "$APP_BUNDLE/Contents/MacOS/NeatShot")): $APP_BUNDLE"
