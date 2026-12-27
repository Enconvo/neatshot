#!/bin/zsh
set -eu

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_PATH="${1:?Usage: build-icon.sh output.icns [source.png]}"
SOURCE_IMAGE="${2:-$PROJECT_DIR/Resources/AppIcon.png}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/enshot-icon.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
ICONSET_DIR="$WORK_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR" "$(dirname "$OUTPUT_PATH")"

for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$SOURCE_IMAGE" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$SOURCE_IMAGE" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$OUTPUT_PATH"
