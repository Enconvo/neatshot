#!/bin/zsh
# Compiles Resources/Assets.xcassets (the AccentColor that Info.plist's NSAccentColorName names, so native
# switches, checkboxes and focus rings use the NeatShot blue) into Assets.car in the given Resources folder.
# The app icon is not in the catalog: build-icon.sh makes AppIcon.icns. Also writes Acknowledgements.txt, the licenses
# of the libraries built in, for Settings › General › Open source licenses.
#   build-assets.sh APP.app/Contents/Resources
set -eu

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="${1:?Usage: build-assets.sh APP.app/Contents/Resources}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/enshot-assets.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
mkdir -p "$OUTPUT_DIR"
xcrun actool "$PROJECT_DIR/Resources/Assets.xcassets" --compile "$OUTPUT_DIR" --platform macosx \
    --minimum-deployment-target 14.0 --output-partial-info-plist "$WORK_DIR/partial.plist" \
    --output-format human-readable-text --notices --warnings --errors >/dev/null
[[ -f "$OUTPUT_DIR/Assets.car" ]] || { echo "actool produced no Assets.car" >&2; exit 1; }

{
    echo "NeatShot includes the following open source software."
    echo
    echo "=============================================================================="
    echo "$(head -1 "$PROJECT_DIR/Vendor/Sparkle/VERSION"): MIT"
    echo "=============================================================================="
    cat "$PROJECT_DIR/Vendor/Sparkle/LICENSE"
    echo
    cat "$PROJECT_DIR/Vendor/libcaesium/THIRD-PARTY-NOTICES.txt"
} > "$OUTPUT_DIR/Acknowledgements.txt"
