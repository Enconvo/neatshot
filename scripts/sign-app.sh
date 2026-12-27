#!/bin/zsh
set -eu

APP_BUNDLE="${1:?Usage: sign-app.sh app-bundle [entitlements.plist]}"
SIGNING_IDENTITY="${ENSHOT_SIGNING_IDENTITY:-Developer ID Application: THE GREAT LIONHEART PTE. LTD. (X7R8N6MMSU)}"
SIGNING_OPTIONS=(--force --sign "$SIGNING_IDENTITY")

if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    # CI may explicitly produce an ad-hoc artifact without a private certificate.
    # Never silently fall back: ad-hoc updates change the privacy permission identity.
    echo "Warning: explicit ad-hoc signing; changed builds may require privacy permissions and Keychain access again." >&2
    SIGNING_OPTIONS+=(--timestamp=none)
else
    if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGNING_IDENTITY"; then
        cat >&2 <<EOF
Error: code-signing certificate not found in Keychain: $SIGNING_IDENTITY

To sign with your own certificate:
  ENSHOT_SIGNING_IDENTITY="Your Certificate Name" zsh scripts/build-debug.sh

To build with explicit ad-hoc signing (no certificate needed):
  ENSHOT_SIGNING_IDENTITY=- zsh scripts/build-debug.sh

This script does not fall back to ad-hoc signing automatically: ad-hoc signing
changes the app's identity on every rebuild, so macOS will ask again for privacy
permissions (Screen Recording, Accessibility, Microphone) and Keychain access
after rebuilds.
EOF
        exit 1
    fi
    if [[ -n "${2:-}" ]]; then
        # Local Debug installs need a stable certificate, but no network timestamp.
        SIGNING_OPTIONS+=(--timestamp=none)
    else
        SIGNING_OPTIONS+=(--timestamp)
    fi
fi

if [[ -n "${2:-}" ]]; then
    SIGNING_OPTIONS+=(--entitlements "$2")
fi

for library in "$APP_BUNDLE"/Contents/Frameworks/*.dylib(N); do
    codesign "${SIGNING_OPTIONS[@]}" "$library"
done
codesign "${SIGNING_OPTIONS[@]}" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
