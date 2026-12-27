#!/bin/zsh
# Build only on the build host. No account-management credentials are needed by the SDKs.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$PROJECT_DIR/.build/observability-sdk"
mkdir -p "$OUTPUT/NeatShotTelemetry.swiftmodule"
ARCHS=("${@:-$(uname -m)}")
for arch in "${ARCHS[@]}"; do
    CACHE="$PROJECT_DIR/.build/observability-$arch"
    swift build --package-path "$PROJECT_DIR/Packages/Observability" --scratch-path "$CACHE" \
        --configuration release --arch "$arch" --product NeatShotTelemetry -Xswiftc -g
    BIN="$(swift build --package-path "$PROJECT_DIR/Packages/Observability" --scratch-path "$CACHE" --configuration release --arch "$arch" --show-bin-path)"
    cp "$BIN/libNeatShotTelemetry.dylib" "$OUTPUT/libNeatShotTelemetry-$arch.dylib"
    for ext in swiftmodule swiftdoc swiftsourceinfo; do
        if [[ -f "$BIN/Modules/NeatShotTelemetry.$ext" ]]; then
            cp "$BIN/Modules/NeatShotTelemetry.$ext" "$OUTPUT/NeatShotTelemetry.swiftmodule/$arch-apple-macos.$ext"
        fi
    done
    for bundle in "$BIN"/*.bundle(N); do
        rm -rf "$OUTPUT/${bundle:t}"
        ditto "$bundle" "$OUTPUT/${bundle:t}"
    done
    SENTRY_MANIFEST="$CACHE/artifacts/observability/Sentry/Sentry.xcframework/macos-arm64_arm64e_x86_64/Sentry.framework/Versions/A/Resources/PrivacyInfo.xcprivacy"
    mkdir -p "$OUTPUT/Sentry.bundle/Contents/Resources"
    cp "$SENTRY_MANIFEST" "$OUTPUT/Sentry.bundle/Contents/Resources/PrivacyInfo.xcprivacy"
    /usr/bin/python3 - "$OUTPUT/Sentry.bundle/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump({'CFBundleIdentifier': 'io.sentry.sdk.privacy', 'CFBundlePackageType': 'BNDL'}, f)
PY
    {
        for dep in "$CACHE/checkouts/posthog-ios"; do
            echo "${dep:t} — ${$(head -1 "$dep/LICENSE"):-Open source SDK}"
            cat "$dep/LICENSE"
            cat "$dep/vendor/PHPLCrashReporter/LICENSE" "$dep/vendor/libwebp/COPYING"
            echo
        done
        cat "$PROJECT_DIR/Packages/Observability/Sentry-LICENSE"
    } > "$OUTPUT/Acknowledgements-observability.txt"
done
INPUTS=()
for arch in "${ARCHS[@]}"; do INPUTS+=("$OUTPUT/libNeatShotTelemetry-$arch.dylib"); done
lipo -create "${INPUTS[@]}" -output "$OUTPUT/libNeatShotTelemetry.dylib"
install_name_tool -id @rpath/libNeatShotTelemetry.dylib "$OUTPUT/libNeatShotTelemetry.dylib"
dsymutil "$OUTPUT/libNeatShotTelemetry.dylib" -o "$OUTPUT/libNeatShotTelemetry.dylib.dSYM"
