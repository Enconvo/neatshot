# Shared by Debug and Release builds. Validates ENSHOT_SHARE_SERVER and writes ShareServer to Info.plist.
configure_share_server() {
    local plist="$1"
    local raw="${ENSHOT_SHARE_SERVER:-}"
    /usr/libexec/PlistBuddy -c "Delete :ShareServer" "$plist" 2>/dev/null || true
    if [[ -z "$raw" ]]; then
        echo "Share server: disabled (ENSHOT_SHARE_SERVER not set; link sharing is off in this build)."
        return 0
    fi
    /usr/bin/python3 - "$raw" <<'PY'
import ipaddress, re, sys, urllib.parse

raw = sys.argv[1]
def fail(reason):
    raise SystemExit(f"Invalid ENSHOT_SHARE_SERVER ({reason}): expected an https:// origin with a host and no path, query, fragment or credentials.")

if any(c.isspace() or ord(c) < 0x20 or ord(c) == 0x7f for c in raw):
    fail("contains whitespace or control characters")
if "\\" in raw or "?" in raw or "#" in raw:
    fail("must not contain a query, fragment or backslash")
if not raw.startswith("https://"):
    fail("must start with https://")

try:
    parsed = urllib.parse.urlsplit(raw)
except ValueError:
    fail("malformed URL")

if parsed.scheme != "https" or parsed.path != "" or parsed.query != "" or parsed.fragment != "":
    fail("must not include a path, query or fragment")
if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
    fail("must not include credentials")
if parsed.netloc.endswith(":"):
    fail("empty port")

host = parsed.hostname
if not host:
    fail("missing host")
try:
    port = parsed.port
except ValueError:
    fail("invalid port")
if port is not None and not (1 <= port <= 65535):
    fail("port out of range")

is_ip = False
try:
    ipaddress.ip_address(host)
    is_ip = True
except ValueError:
    pass
if not is_ip:
    if len(host) > 253 or host.startswith(".") or host.endswith(".") or ".." in host:
        fail("invalid host")
    labels = host.split(".")
    if not all(re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label) for label in labels):
        fail("invalid host")
PY
    /usr/libexec/PlistBuddy -c "Add :ShareServer string $raw" "$plist"
    echo "Share server: $raw"
}
