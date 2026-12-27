#!/bin/zsh
set -eu
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURE_DIR="$PROJECT_DIR/build/fixtures/ENShotFixture.app"
mkdir -p "$FIXTURE_DIR/Contents/MacOS"
swiftc -D ACCEPTANCE_FIXTURE -target "$(uname -m)-apple-macosx14.0" -framework Cocoa -framework WebKit \
    "$PROJECT_DIR/Tests/FixtureApp.swift" "$PROJECT_DIR/Tests/WebScrollFixture.swift" "$PROJECT_DIR/Tests/WideTableFixture.swift" "$PROJECT_DIR/Tests/DragSourceFixture.swift" -o "$FIXTURE_DIR/Contents/MacOS/ENShotFixture"
python3 - "$FIXTURE_DIR" <<'PY'
from pathlib import Path
import plistlib
import sys
(Path(sys.argv[1]) / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'com.lionheart.enshort.fixture', 'CFBundleName': 'ENShotFixture',
    'CFBundleExecutable': 'ENShotFixture', 'CFBundlePackageType': 'APPL', 'NSHighResolutionCapable': True,
    'LSMinimumSystemVersion': '14.0'
}))
PY
codesign --force --sign - "$FIXTURE_DIR"
