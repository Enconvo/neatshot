#!/bin/zsh
# Only debug symbols, never source bundles or account credentials, are uploaded.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLI="${SENTRY_CLI:-$PROJECT_DIR/.build/tools/sentry-cli}"
TOKEN_FILE="$PROJECT_DIR/.build/sentry-upload-token"
if [[ -z "${SENTRY_AUTH_TOKEN:-}" && -f "$TOKEN_FILE" ]]; then
    export SENTRY_AUTH_TOKEN="$(cat "$TOKEN_FILE")"
fi
[[ -n "${SENTRY_AUTH_TOKEN:-}" ]] || { echo 'Set SENTRY_AUTH_TOKEN (org:ci) for symbol upload.' >&2; exit 2; }
[[ -x "$CLI" ]] || { echo 'Install sentry-cli or set SENTRY_CLI to its path.' >&2; exit 2; }
(( $# > 0 )) || { echo 'Usage: upload-debug-symbols.sh app.dSYM telemetry.dSYM (or their ZIPs)' >&2; exit 2; }
exec "$CLI" debug-files upload --org beijing-guangxu-yichen-technol --project neatshot \
    --type dsym --no-sources --wait-for 60 "$@"
