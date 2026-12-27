#!/bin/zsh
# Embeds Sparkle.framework into a Release app built by build-release.sh and signs it inside-out with the
# hardened runtime and a secure timestamp, as notarization requires.
#   sign-release.sh NeatShot.app
set -eu

APP_BUNDLE="${1:?Usage: sign-release.sh app-bundle}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SIGNING_IDENTITY="${ENSHOT_SIGNING_IDENTITY:-Developer ID Application: THE GREAT LIONHEART PTE. LTD. (X7R8N6MMSU)}"
FRAMEWORK="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
SPARKLE="$FRAMEWORK/Versions/B"

OPTIONS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    # CI without the certificate: an ad-hoc artifact that can't be notarized.
    echo "Warning: explicit ad-hoc signing; this build can't be notarized or update itself, and rebuilds will require privacy permissions and Keychain access again." >&2
    OPTIONS+=(--timestamp=none)
else
    if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGNING_IDENTITY"; then
        cat >&2 <<EOF
Error: code-signing certificate not found in Keychain: $SIGNING_IDENTITY

To sign with your own certificate:
  ENSHOT_SIGNING_IDENTITY="Your Certificate Name" ./build.sh

To build with explicit ad-hoc signing (no certificate needed):
  ENSHOT_SIGNING_IDENTITY=- ./build.sh

This script does not fall back to ad-hoc signing automatically: ad-hoc signing
changes the app's identity on every rebuild, so macOS will ask again for privacy
permissions (Screen Recording, Accessibility, Microphone) and Keychain access
after rebuilds (and ad-hoc builds cannot be notarized or self-updated).
EOF
        exit 1
    fi
    OPTIONS+=(--options runtime --timestamp)
fi

rm -rf "$FRAMEWORK"
mkdir -p "$APP_BUNDLE/Contents/Frameworks"
ditto "$PROJECT_DIR/Vendor/Sparkle/Sparkle.framework" "$FRAMEWORK"
# NeatShot isn't sandboxed: Sparkle uses its XPC services only for sandboxed apps.
rm -rf "$FRAMEWORK/XPCServices" "$SPARKLE/XPCServices"
rm -rf "$FRAMEWORK/Headers" "$FRAMEWORK/PrivateHeaders" "$FRAMEWORK/Modules" \
    "$SPARKLE/Headers" "$SPARKLE/PrivateHeaders" "$SPARKLE/Modules"

# Inside-out: nested helpers, then the framework, then the app.
codesign "${OPTIONS[@]}" "$SPARKLE/Autoupdate"
codesign "${OPTIONS[@]}" "$SPARKLE/Updater.app"
codesign "${OPTIONS[@]}" "$FRAMEWORK"
for library in "$APP_BUNDLE"/Contents/Frameworks/*.dylib(N); do
    codesign "${OPTIONS[@]}" "$library"
done
codesign "${OPTIONS[@]}" --entitlements "$PROJECT_DIR/Resources/Release.entitlements" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
