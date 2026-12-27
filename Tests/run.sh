#!/bin/zsh
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$PROJECT_DIR/scripts/observability.zsh"
zsh "$PROJECT_DIR/scripts/build-observability.sh" "$(uname -m)"
mkdir -p "$PROJECT_DIR/build/tests"
rm -f "$PROJECT_DIR/build/tests/results.log" "$PROJECT_DIR/build/tests/report.json"
SOURCES=("$PROJECT_DIR"/Sources/*.swift "$PROJECT_DIR"/Packages/NeatShotKit/Sources/NeatShotKit/*.swift)
SOURCES=("${(@)SOURCES:#*/main.swift}")
TESTS=("$PROJECT_DIR"/Tests/*.swift)
TESTS=("${(@)TESTS:#*/FixtureApp.swift}")
# Keep the compiler's dependency graph between runs. Batch mode avoids parsing every other source
# once per primary file; bound parallelism so a test rebuild does not exhaust desktop memory.
python3 - "$PROJECT_DIR" "${SOURCES[@]}" "${TESTS[@]}" <<'PY'
import json
from pathlib import Path
import sys
project = Path(sys.argv[1])
objects = project / 'build/tests/objects'
objects.mkdir(parents=True, exist_ok=True)
outputs = {'': {'swift-dependencies': str(objects / 'master.swiftdeps')}}
for source in map(Path, sys.argv[2:]):
    stem = objects / (source.parent.name + '-' + source.stem)
    outputs[str(source)] = {'object': str(stem) + '.o', 'swift-dependencies': str(stem) + '.swiftdeps'}
(project / 'build/tests/output-file-map.json').write_text(json.dumps(outputs, indent=2) + '\n')
PY
swiftc -incremental -enable-batch-mode -j 4 -output-file-map "$PROJECT_DIR/build/tests/output-file-map.json" \
    "${OBSERVABILITY_FLAGS[@]}" -Xlinker -rpath -Xlinker "$OBSERVABILITY_DIR" \
    -target "$(uname -m)-apple-macosx14.0" \
    -framework Cocoa -framework Carbon -framework CoreImage \
    -framework ScreenCaptureKit -framework Vision -framework ServiceManagement \
    -I "$PROJECT_DIR/Vendor/libcaesium/include" -L "$PROJECT_DIR/Vendor/libcaesium/lib" -Xlinker -dead_strip \
    -D DEBUG "${SOURCES[@]}" "${TESTS[@]}" \
    -o "$PROJECT_DIR/build/tests/ScreenshotTests"
# A check stuck in a modal loop (an off-screen menu, an alert) would hold the shared test lock forever:
# the run is killed after ENSHOT_TEST_TIMEOUT seconds; the last PASS line shows where it stopped.
# A selected-suites run gets 15 minutes; the full run takes far longer.
TIMEOUT="${ENSHOT_TEST_TIMEOUT:-$([[ -n "${ENSHOT_TEST_ONLY:-}" ]] && echo 900 || echo 5400)}"
set +e
ENSHOT_PROJECT_DIR="$PROJECT_DIR" perl -e 'alarm shift; exec @ARGV' "$TIMEOUT" \
    "$PROJECT_DIR/build/tests/ScreenshotTests" "$PROJECT_DIR/build/tests/annotation-preview.png" 2>&1 | tee "$PROJECT_DIR/build/tests/results.log"
code=${pipestatus[1]}
set -e
if (( code == 142 )); then echo "FAIL: test run timed out after ${TIMEOUT}s; it hung after the last PASS above" | tee -a "$PROJECT_DIR/build/tests/results.log"; fi
(( code == 0 )) || exit $code
python3 - "$PROJECT_DIR/build/tests" <<'PY'
from datetime import datetime, timezone
import json
from pathlib import Path
import socket
import sys
directory = Path(sys.argv[1])
checks = [line[6:] for line in (directory / 'results.log').read_text().splitlines() if line.startswith('PASS: ')]
(directory / 'report.json').write_text(json.dumps({
    'host': socket.gethostname(), 'completedAt': datetime.now(timezone.utc).isoformat(),
    'passed': len(checks), 'checks': checks,
    'liveCaptureVerified': False,
    'note': 'AppKit, persistence, image processing and export checks; live capture and event delivery require separate runtime verification.'
}, indent=2) + '\n')
PY
