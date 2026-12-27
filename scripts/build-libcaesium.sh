#!/bin/zsh
# Rebuilds Vendor/libcaesium: libcaesium (Rust, Apache-2.0, patched by Vendor/libcaesium/no-imagequant.patch to
# remove GPL-3.0-or-later imagequant and lodepng) as a universal arm64 + x86_64 static library for in-process image
# compression (ImageCompressor.swift). Builds on this Mac and writes straight into Vendor/libcaesium/.
#   build-libcaesium.sh
# Needs rustup (~/.cargo) with the aarch64-apple-darwin and x86_64-apple-darwin targets installed.
set -euo pipefail

VERSION="0.21.2"
# crates.io's checksum of libcaesium-$VERSION.crate (index.crates.io/li/bc/libcaesium).
SHA256="df1df8400bf799b8d4d1271e6634a646e1e5112fe9e23dfd6bf792bcbdfa0184"
# Only the formats NeatShot writes: PNG (lossless via oxipng), JPEG and WebP (HEIC is left as it is).
FEATURES="png,jpg,webp,parallel"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$PROJECT_DIR/Vendor/libcaesium"
PATCH="$VENDOR/no-imagequant.patch"

[[ -f "$PATCH" ]] || { echo "Missing patch: $PATCH" >&2; exit 1; }

export PATH="$HOME/.cargo/bin:$PATH"
# The app's deployment target (swiftc -target …-apple-macosx14.0), for the Rust and the bundled C code alike.
export MACOSX_DEPLOYMENT_TARGET=14.0
WORK="$PROJECT_DIR/build/libcaesium"
SOURCE="$WORK/libcaesium-$VERSION"
mkdir -p "$WORK"
if [[ ! -f "$WORK/libcaesium.crate" ]]; then
    curl -sSfL -A "neatshot-build" -o "$WORK/libcaesium.crate" "https://static.crates.io/crates/libcaesium/libcaesium-$VERSION.crate"
fi
echo "$SHA256  $WORK/libcaesium.crate" | shasum -a 256 -c -
# Always unpack a clean source tree and apply the patch so an old unpatched build/libcaesium is never reused.
rm -rf "$SOURCE"
tar -xzf "$WORK/libcaesium.crate" -C "$WORK"
patch -d "$SOURCE" -p1 < "$PATCH"

cd "$SOURCE"
# Check every dependency crate's license across both architectures before installing anything.
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    cargo tree --locked --no-default-features --features "$FEATURES" --target "$target" -e normal --prefix none \
        -f "{p}|{l}" | sed 's/ (\*)$//; s/ (\/[^)]*)//'
done | sort -u > "$WORK/crates.txt"
if grep -iE '\|.*GPL' "$WORK/crates.txt" >&2; then
    echo "Refusing to build/install libcaesium: GPL-licensed crate present in dependency tree." >&2
    exit 1
fi

LIBS=()
CARGO_HOME_DIR="${CARGO_HOME:-$HOME/.cargo}"
RUSTUP_HOME_DIR="${RUSTUP_HOME:-$HOME/.rustup}"
REMAP_FLAGS=(
    "--remap-path-prefix=$HOME/.cargo=/cargo"
    "--remap-path-prefix=$HOME/.rustup=/rustup"
    "--remap-path-prefix=$SOURCE=/libcaesium"
)
[[ "$CARGO_HOME_DIR" == "$HOME/.cargo" ]] || REMAP_FLAGS+=("--remap-path-prefix=$CARGO_HOME_DIR=/cargo")
[[ "$RUSTUP_HOME_DIR" == "$HOME/.rustup" ]] || REMAP_FLAGS+=("--remap-path-prefix=$RUSTUP_HOME_DIR=/rustup")

# Remap build-machine paths for Rust without dropping flags from the crate, cargo config, or caller environment.
CARGO_CONFIG_ARGS=()
if [[ -n "${CARGO_ENCODED_RUSTFLAGS:-}" ]]; then
    SEP=$'\x1f'
    for flag in "${REMAP_FLAGS[@]}"; do
        CARGO_ENCODED_RUSTFLAGS+="${SEP}${flag}"
    done
    export CARGO_ENCODED_RUSTFLAGS
elif [[ -n "${RUSTFLAGS:-}" ]]; then
    export RUSTFLAGS="$RUSTFLAGS ${REMAP_FLAGS[*]}"
else
    RUSTFLAGS_TOML="$(/usr/bin/python3 -c 'import json, sys; print("build.rustflags=" + json.dumps(sys.argv[1:]))' "${REMAP_FLAGS[@]}")"
    CARGO_CONFIG_ARGS=(--config "$RUSTFLAGS_TOML")
fi

# Remap build-machine paths for bundled C libraries (mozjpeg, libwebp, libdeflate) while preserving caller CFLAGS.
C_REMAP_FLAGS="-ffile-prefix-map=$HOME/.cargo=/cargo -ffile-prefix-map=$HOME/.rustup=/rustup -ffile-prefix-map=$SOURCE=/libcaesium"
[[ "$CARGO_HOME_DIR" == "$HOME/.cargo" ]] || C_REMAP_FLAGS+=" -ffile-prefix-map=$CARGO_HOME_DIR=/cargo"
[[ "$RUSTUP_HOME_DIR" == "$HOME/.rustup" ]] || C_REMAP_FLAGS+=" -ffile-prefix-map=$RUSTUP_HOME_DIR=/rustup"
export CFLAGS="${CFLAGS:+$CFLAGS }$C_REMAP_FLAGS"

for target in aarch64-apple-darwin x86_64-apple-darwin; do
    # --locked: the dependency versions the release was published with (patched Cargo.lock).
    cargo rustc --release --locked --lib --no-default-features --features "$FEATURES" --target "$target" --crate-type staticlib "${CARGO_CONFIG_ARGS[@]}"
    LIBS+=("$SOURCE/target/$target/release/libcaesium.a")
done
lipo -create -output "$WORK/libcaesium.a" "${LIBS[@]}"
# Debug symbols and local symbols aren't needed to link it.
strip -S -x "$WORK/libcaesium.a" 2>/dev/null || true

# Refuse to install if any build-machine home path leaked into the static library.
strings -a "$WORK/libcaesium.a" > "$WORK/strings.txt"
if grep -Fq "$HOME" "$WORK/strings.txt"; then
    echo "Refusing to install libcaesium.a: build-machine path ($HOME) still present in library:" >&2
    grep -F -m 5 "$HOME" "$WORK/strings.txt" >&2
    exit 1
fi

# The license of every crate built into the library, with its license files, for the app's Open Source Licenses.
/usr/bin/python3 - "$WORK/crates.txt" "$CARGO_HOME_DIR/registry/src" "$SOURCE" "$WORK/THIRD-PARTY-NOTICES.txt" <<'PY'
import glob, os, sys
crates, registry, source, out = sys.argv[1:]
names = ("LICENSE", "LICENCE", "COPYING", "COPYRIGHT", "NOTICE", "README.ijg")
with open(out, "w") as notices:
    notices.write("Libraries built into NeatShot's image compression (libcaesium, patched for lossless PNG), with their licenses.\n")
    for line in open(crates):
        package, license = line.strip().split("|", 1)
        name, version = package.split(" v")
        folder = source if name == "libcaesium" else next(iter(glob.glob(f"{registry}/*/{name}-{version}")), None)
        notices.write(f"\n{'=' * 78}\n{name} {version}: {license}\n{'=' * 78}\n")
        if not folder:
            continue
        files = sorted(f for f in glob.glob(f"{folder}/**/*", recursive=True)
                       if os.path.isfile(f) and os.path.basename(f).upper().startswith(names) and "/target/" not in f
                       and "/tests/" not in f and "/test/" not in f)
        for path in files:
            notices.write(f"\n--- {os.path.relpath(path, folder)} ---\n")
            notices.write(open(path, errors="replace").read().strip() + "\n")
PY

mkdir -p "$VENDOR/lib"
cp "$WORK/libcaesium.a" "$VENDOR/lib/libcaesium.a"
cp "$WORK/THIRD-PARTY-NOTICES.txt" "$VENDOR/THIRD-PARTY-NOTICES.txt"
echo "libcaesium $VERSION (patched): $VENDOR/lib/libcaesium.a ($(lipo -archs "$VENDOR/lib/libcaesium.a"), $(du -h "$VENDOR/lib/libcaesium.a" | cut -f1))"
echo "Notices: $VENDOR/THIRD-PARTY-NOTICES.txt"
