# Third-Party Notices

This file lists the third-party software vendored in this repository or linked when building NeatShot, with versions and license identifiers taken from the files in this repository.

## Upstream Codebase

- **WeChatShot** (`https://github.com/zwkere/WeChatShot`)
  - **License:** MIT (`LICENSE`, `Copyright (c) 2026 WeChatShot Contributors`)

## Vendored in the macOS App Build

### Sparkle (`Vendor/Sparkle/`)

- **Version:** `2.10.0` (source: `Vendor/Sparkle/VERSION`, sha256 `c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c`)
- **Vendored artifacts:** `Sparkle.framework`, `bin/{generate_keys,sign_update,generate_appcast,BinaryDelta}`, `LICENSE` (linked and embedded in Release builds)
- **License:** MIT (`Vendor/Sparkle/LICENSE`)
- **External components noted in `Vendor/Sparkle/LICENSE`:**
  - `bsdiff` `4.3` (`bsdiff.c`, `bspatch.c`): 2-clause BSD
  - `sais-lite` (`2010/08/07`, `sais.c`, `sais.h`): MIT
  - `orlp/ed25519`: zlib-style permissive license
  - `SUSignatureVerifier.m`: 2-clause BSD

### libcaesium (`Vendor/libcaesium/`)

- **Version:** `0.21.2` (modified; source: `Vendor/libcaesium/VERSION`, upstream crate sha256 `df1df8400bf799b8d4d1271e6634a646e1e5112fe9e23dfd6bf792bcbdfa0184`)
- **Modification:** Patched before compilation by `Vendor/libcaesium/no-imagequant.patch` to remove `imagequant` (`GPL-3.0-or-later`) and `lodepng` so PNG compression uses lossless `oxipng` only; no GPL-licensed crate is compiled into `libcaesium.a`.
- **Vendored artifacts:** `lib/libcaesium.a` (universal static library built with Cargo features `png,jpg,webp,parallel` for `aarch64` + `x86_64`, statically linked into Debug, Release, and test app builds), `include/libcaesium.h`, `include/module.modulemap`, `no-imagequant.patch`, `LICENSE`, `THIRD-PARTY-NOTICES.txt`
- **Wrapper license:** Apache-2.0 (`Vendor/libcaesium/LICENSE`)
- **All crates compiled into `Vendor/libcaesium/lib/libcaesium.a`** (from `Vendor/libcaesium/THIRD-PARTY-NOTICES.txt`, which carries their full license texts):
  - `adler2` `2.0.1`: `0BSD OR MIT OR Apache-2.0`
  - `bitflags` `2.11.0`: `MIT OR Apache-2.0`
  - `bumpalo` `3.19.1`: `MIT OR Apache-2.0`
  - `bytemuck` `1.25.0`: `Zlib OR Apache-2.0 OR MIT`
  - `byteorder-lite` `0.1.0`: `Unlicense OR MIT`
  - `bytes` `1.12.1`: `MIT`
  - `cfb` `0.14.0`: `MIT`
  - `cfg-if` `1.0.4`: `MIT OR Apache-2.0`
  - `crc32fast` `1.5.0`: `MIT OR Apache-2.0`
  - `crossbeam-deque` `0.8.6`: `MIT OR Apache-2.0`
  - `crossbeam-epoch` `0.9.18`: `MIT OR Apache-2.0`
  - `crossbeam-utils` `0.8.21`: `MIT OR Apache-2.0`
  - `either` `1.15.0`: `MIT OR Apache-2.0`
  - `equivalent` `1.0.2`: `Apache-2.0 OR MIT`
  - `fdeflate` `0.3.7`: `MIT OR Apache-2.0`
  - `flate2` `1.1.9`: `MIT OR Apache-2.0`
  - `fnv` `1.0.7`: `Apache-2.0 / MIT`
  - `hashbrown` `0.17.1`: `MIT OR Apache-2.0`
  - `image` `0.25.10`: `MIT OR Apache-2.0`
  - `image-webp` `0.2.4`: `MIT OR Apache-2.0`
  - `img-parts` `0.4.0`: `MIT OR Apache-2.0`
  - `imgref` `1.12.2`: `CC0-1.0 OR Apache-2.0`
  - `indexmap` `2.14.0`: `Apache-2.0 OR MIT`
  - `infer` `0.22.0`: `MIT`
  - `kamadak-exif` `0.6.1`: `BSD-2-Clause`
  - `libc` `0.2.189`: `MIT OR Apache-2.0`
  - `libcaesium` `0.21.2`: `Apache-2.0`
  - `libdeflate-sys` `1.25.2`: `Apache-2.0`
  - `libdeflater` `1.25.2`: `Apache-2.0`
  - `libwebp-sys` `0.9.5`: `MIT` (bundles `libwebp` under `BSD-3-Clause`, noted in `Vendor/libcaesium/VERSION`)
  - `log` `0.4.33`: `MIT OR Apache-2.0`
  - `miniz_oxide` `0.8.9`: `MIT OR Zlib OR Apache-2.0`
  - `moxcms` `0.8.1`: `BSD-3-Clause OR Apache-2.0`
  - `mozjpeg-sys` `2.2.3`: `IJG AND Zlib AND BSD-3-Clause`
  - `mutate_once` `0.1.2`: `BSD-2-Clause`
  - `num-traits` `0.2.19`: `MIT OR Apache-2.0`
  - `oxipng` `10.2.0`: `MIT`
  - `png` `0.18.0`: `MIT OR Apache-2.0`
  - `pxfm` `0.1.27`: `BSD-3-Clause OR Apache-2.0`
  - `quick-error` `2.0.1`: `MIT/Apache-2.0`
  - `rayon` `1.12.0`: `MIT OR Apache-2.0`
  - `rayon-core` `1.13.0`: `MIT OR Apache-2.0`
  - `rgb` `0.8.53`: `MIT`
  - `rustc-hash` `2.1.3`: `Apache-2.0 OR MIT`
  - `simd-adler32` `0.3.8`: `MIT`
  - `uuid` `1.21.0`: `Apache-2.0 OR MIT`
  - `web-time` `1.1.0`: `MIT OR Apache-2.0`
  - `webp` `0.3.1`: `MIT OR Apache-2.0`
  - `zopfli` `0.8.3`: `Apache-2.0`
  - `zune-core` `0.5.1`: `MIT OR Apache-2.0 OR Zlib`
  - `zune-jpeg` `0.5.12`: `MIT OR Apache-2.0 OR Zlib`

## Linked via Swift Package Manager (`Packages/Observability/`)

Built into `libNeatShotTelemetry.dylib` by `scripts/build-observability.sh` and linked into the app (disabled at runtime unless valid public ingestion keys are embedded via `Config/Observability.plist` and the user opts in):

- **posthog-ios** `3.93.1` (`https://github.com/PostHog/posthog-ios.git`, revision `990479a3a4ef860f78099ead840b636fd7849c2e` in `Packages/Observability/Package.resolved`)
  - **License:** MIT (includes vendored `PHPLCrashReporter` under MIT with `protobuf-c` under Apache-2.0, and `libwebp` under BSD-3-Clause; copied into `Acknowledgements-observability.txt` at build time)
- **sentry-cocoa** `9.32.0` (`Sentry.xcframework.zip`, checksum `ae8864b653ede36cea934552348941b92f6dcd5d7e94c3227d8a9bb168256bcc` in `Packages/Observability/Package.swift`)
  - **License:** MIT (`Packages/Observability/Sentry-LICENSE`)

## Website and Cloudflare Worker Tooling (Not Linked into the macOS App)

### Website (`website/`)

- **Vendored font files in `website/assets/fonts/`** (used at build time by `website/src/lib/og.mjs` for Open Graph image generation): `Geist-Regular.ttf`, `Geist-Medium.ttf`, `Geist-SemiBold.ttf`, `GeistMono-Regular.ttf` (no standalone font license file is currently checked into `website/assets/fonts/`).
- **Direct npm dependencies (`website/package.json`):** `astro` `7.3.5`, `@astrojs/sitemap` `3.7.4`, `@fontsource-variable/geist` `5.3.0`, `@fontsource-variable/geist-mono` `5.3.0`, `@resvg/resvg-js` `2.6.2`, `sharp` `0.35.5` (exact resolved versions and licenses are recorded in `website/package-lock.json`).

### Cloudflare Workers (`cloud/share/`, `cloud/voice/`)

- Worker runtime files under `src/` have no npm runtime dependencies.
- **Dev/test dependencies (`package.json`):** `vitest` `4.1.11`, `@vitest/runner` `4.1.11`, `@vitest/snapshot` `4.1.11`, `@cloudflare/vitest-plugin` `1.3.7`, `wrangler` `4.148.0` (exact resolved versions and licenses are recorded in each directory's `package-lock.json`).
