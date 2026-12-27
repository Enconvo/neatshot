# Shared by Debug, Release, regression and typecheck builds. Source after PROJECT_DIR is set.
OBSERVABILITY_DIR="$PROJECT_DIR/.build/observability-sdk"
OBSERVABILITY_FLAGS=(-I "$OBSERVABILITY_DIR" -L "$OBSERVABILITY_DIR" -lNeatShotTelemetry)

embed_observability() {
    local app="$1"
    mkdir -p "$app/Contents/Frameworks" "$app/Contents/Resources"
    ditto "$OBSERVABILITY_DIR/libNeatShotTelemetry.dylib" "$app/Contents/Frameworks/libNeatShotTelemetry.dylib"
    for bundle in "$OBSERVABILITY_DIR"/*.bundle(N); do
        ditto "$bundle" "$app/Contents/Resources/${bundle:t}"
    done
    cat "$OBSERVABILITY_DIR/Acknowledgements-observability.txt" >> "$app/Contents/Resources/Acknowledgements.txt"
    # These are public client-side ingestion keys. Never put Sentry auth tokens in this file.
    local config="${ENSHOT_OBSERVABILITY_CONFIG:-$PROJECT_DIR/Config/Observability.plist}"
    local required="${ENSHOT_REQUIRE_OBSERVABILITY:-0}"
    local dest="$app/Contents/Resources/Observability.plist"
    rm -f "$dest"
    if [[ ! -f "$config" ]]; then
        if [[ "$required" == "1" ]]; then
            echo "Missing SDK configuration: copy Config/Observability.example.plist to Config/Observability.plist and fill in the keys." >&2
            return 1
        fi
        echo "Observability: disabled (no $config; telemetry will stay off in this build)."
        return 0
    fi
    plutil -lint "$config" >/dev/null
    /usr/bin/python3 - "$config" "$dest" "$required" <<'PY'
import plistlib, sys, urllib.parse

src, dest, required = sys.argv[1], sys.argv[2], sys.argv[3] == '1'
with open(src, 'rb') as f:
    raw = plistlib.load(f)
if not isinstance(raw, dict):
    raise SystemExit('Invalid public SDK ingestion configuration: top-level plist must be a dictionary')

token = raw.get('PostHogProjectToken', '')
host_raw = raw.get('PostHogHost', '')
dsn_raw = raw.get('SentryDSN', '')
if not all(isinstance(v, str) for v in (token, host_raw, dsn_raw)):
    raise SystemExit('Invalid public SDK ingestion configuration: keys must be strings')

host = urllib.parse.urlparse(host_raw)
dsn = urllib.parse.urlparse(dsn_raw)
host_valid = host.scheme == 'https' and bool(host.hostname)

if token == '' and dsn_raw == '':
    if host_raw != '' and not host_valid:
        raise SystemExit('Invalid public SDK ingestion configuration: PostHogHost must be an https URL')
    if required:
        raise SystemExit('Empty public SDK ingestion configuration (required when ENSHOT_REQUIRE_OBSERVABILITY=1)')
    print(f'Observability: disabled (empty telemetry keys in {src}; telemetry will stay off in this build).')
    raise SystemExit(0)

if not (token.startswith('phc_') and host_valid
        and dsn.scheme == 'https' and dsn.hostname and dsn.username and dsn.path.strip('/').isdigit()):
    raise SystemExit('Invalid public SDK ingestion configuration')

# Copy only the known public client keys into the app bundle, never extra fields.
clean = {
    'PostHogProjectToken': token,
    'PostHogHost': host_raw,
    'SentryDSN': dsn_raw,
}
with open(dest, 'wb') as f:
    plistlib.dump(clean, f, fmt=plistlib.FMT_XML)
PY
}
