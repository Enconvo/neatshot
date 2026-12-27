# Contributing to NeatShot

Thank you for your interest in contributing to NeatShot.

## Development Setup

### Requirements

- **Build toolchain:** Xcode 26 / macOS 26 SDK (Swift 6.3). The sources use macOS 26 `SpeechAnalyzer` / `SpeechTranscriber` APIs and a Swift 6 package manifest in `Packages/Observability`.
- **Minimum runtime target:** macOS 14.0 Sonoma or later (Universal: Apple Silicon and Intel).
- **Workers & Website (optional, only if you edit `cloud/` or `website/`):** Node.js 22+ and npm.
- **No accounts or certificates needed:** You do not need a Developer ID certificate, PostHog/Sentry accounts, or `Config/Observability.plist` to build or test locally.

### Building from a Fresh Clone

```zsh
# Ad-hoc signed Debug build (current architecture)
ENSHOT_SIGNING_IDENTITY=- zsh scripts/build-debug.sh

# Ad-hoc signed universal Release build (arm64 + x86_64, DMG + ZIP)
ENSHOT_SIGNING_IDENTITY=- ./build.sh
```

Notes on self-builds:

- **Telemetry, updates, and link sharing are off by default:** When `Config/Observability.plist` is missing or has empty keys, no telemetry configuration is embedded and diagnostics stay off. When `ENSHOT_FEED_URL` is unset, `SUFeedURL` is omitted from `Info.plist` so the app does not contact the official update feed. When `ENSHOT_SHARE_SERVER` is unset, `ShareServer` is omitted from `Info.plist` and Copy Link stays off unless you pass your own `https://` deployment of `cloud/share` (`ENSHOT_SHARE_SERVER=https://share.example.com`).
- **Code signing:** Signing scripts never fall back to ad-hoc signing silently. Passing `ENSHOT_SIGNING_IDENTITY=-` explicitly uses ad-hoc signing; every rebuild changes the app's designated requirement, so macOS will ask again for privacy permissions (Screen Recording, Accessibility, Microphone) and Keychain access. If you rebuild frequently, create a local self-signed code-signing certificate in Keychain Access and pass `ENSHOT_SIGNING_IDENTITY="Your Certificate Name"`.

## Running Tests

### App Regression Checks

Run targeted suites locally with `ENSHOT_TEST_ONLY` (comma-separated suite names from `Tests/main.swift`):

```zsh
ENSHOT_TEST_ONLY=Observability,AppWindows,Localization,MCP,ImageCompression,WebP,ShareLink,OpenImage,SpokenLabels,EmbeddedCapture zsh Tests/run.sh
```

To run the full local regression suite (takes longer and includes off-screen UI checks):

```zsh
zsh Tests/run.sh
```

### Standalone `NeatShotKit` Build

```zsh
swift build --package-path Packages/NeatShotKit
```

### Localization Check

```zsh
python3 -B scripts/l10n.py check
```

### Cloudflare Workers & Website

```zsh
cd cloud/share && npm ci && npm test
cd cloud/voice && npm ci && npm test
cd website && npm ci && npm run build
```

## Localization (`L("...")` and `scripts/l10n.py`)

- Every user-facing string in Swift must use `L("English source text")` with a string literal key (never string interpolation `L("Count: \(n)")`; use format arguments like `L("Count: %d", n)` instead).
- Run `python3 -B scripts/l10n.py check` to verify that all four app languages (`en`, `zh-Hans`, `zh-Hant`, `ja`) have matching keys, non-empty translations, and identical format specifiers.
- Workflow when adding or changing UI strings:
  1. Update the `L("...")` calls in Swift.
  2. Run `python3 -B scripts/l10n.py sync-en` to regenerate `Resources/Localization/en.lproj/Localizable.strings`.
  3. Run `python3 -B scripts/l10n.py missing <lang>` (`zh-Hans`, `zh-Hant`, `ja`) to inspect untranslated keys.
  4. Merge translations with `python3 -B scripts/l10n.py merge <lang> <translations.json>`.
  5. Keep `Packages/NeatShotKit/Sources/NeatShotKit/Resources/*.lproj/Localizable.strings` updated for any shared kit keys.
  6. Re-run `python3 -B scripts/l10n.py check` until it reports `0 problems`.

## `NeatShotKit` Public API Compatibility

`Packages/NeatShotKit` is compiled directly into NeatShot and also consumed standalone as a Swift package by host apps through `EmbeddedCapture` and its public types (`EmbeddedCapture.swift` and `AppWindows.swift`).

- **Keep `NeatShotKit`'s public API source-compatible:** do not rename, remove, or change existing `public` symbols, parameter types/defaults, enum cases, or protocol requirements in ways that break callers.
- **Keep app-shell dependencies out of the kit:** code in `Packages/NeatShotKit/` must not reference types in `Sources/` (Settings, Main window, NeatShot Cloud sharing, Soniox key store, telemetry, updater, MCP server). Reach host features through `NeatShotHost`, `ShareHost`, or `SpokenLabelController.services`.
- Always verify standalone compilation (`swift build --package-path Packages/NeatShotKit`) and `ENSHOT_TEST_ONLY=EmbeddedCapture zsh Tests/run.sh`.

## Pull Request Checklist

- [ ] Changes stay focused and match the surrounding code style.
- [ ] New or fixed behavior is covered by a test that fails without the fix.
- [ ] `ENSHOT_SIGNING_IDENTITY=- zsh scripts/build-debug.sh` succeeds without `Config/Observability.plist`.
- [ ] `swift build --package-path Packages/NeatShotKit` succeeds and `NeatShotKit`'s public API remains source-compatible.
- [ ] Relevant test suites pass through `Tests/run.sh` (and `npm test` / `npm run build` if `cloud/` or `website/` was modified).
- [ ] `python3 -B scripts/l10n.py check` reports `0 problems` (if any UI strings changed).
- [ ] No secrets, `Config/Observability.plist`, signing certificates, `.env` / `.dev.vars` files, or machine-specific paths are included.
