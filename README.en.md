English | [简体中文](README.md)

# NeatShot ✂️ — Native macOS Screenshot, Screen Recording & Annotation App

![Platform](https://img.shields.io/badge/platform-macOS%2014.0%2B-brightgreen)
![Arch](https://img.shields.io/badge/arch-Universal%20(Apple%20Silicon%20%26%20Intel)-blue)
![License](https://img.shields.io/badge/license-MIT-green)

Built on [WeChatShot](https://github.com/zwkere/WeChatShot), with bundle identifier `com.lionheart.enshort`.

**NeatShot** is a lightweight native macOS menu-bar app written with **Swift, AppKit, ScreenCaptureKit, and Vision**. It combines screenshot capture and annotation, scrolling capture, on-device OCR and QR code reading, MP4 and GIF screen recording with a video editor, step-by-step tutorial recording, floating pins and a pixel inspector, iPhone/iPad/Android capture, plus a built-in MCP server and CLI.

---

## 🚀 Quick Start from Source (No Certificate or Accounts Needed)

### Requirements

- **Minimum runtime macOS:** macOS 14.0 Sonoma or later (Universal: Apple Silicon & Intel)
- **Build toolchain:** Xcode 26 / macOS 26 SDK (Swift 6.3, required for macOS 26 `SpeechAnalyzer` / `SpeechTranscriber` APIs and `Packages/Observability`'s Swift 6 manifest)
- **No accounts or private config:** A fresh clone builds without a Developer ID certificate, PostHog/Sentry accounts, or `Config/Observability.plist`.

### Build

```bash
git clone https://github.com/Enconvo/neatshot.git NeatShot
cd NeatShot

# Build Universal Release (arm64 + x86_64, outputs dist/*.dmg and dist/*.zip) with explicit ad-hoc signing
ENSHOT_SIGNING_IDENTITY=- ./build.sh

# Or build Debug for the current architecture (local development) with explicit ad-hoc signing
ENSHOT_SIGNING_IDENTITY=- zsh scripts/build-debug.sh
```

What to know about self-builds:

- **Diagnostics and update checks are off by default:** Without `Config/Observability.plist` (or when its keys are empty), no telemetry configuration is embedded and diagnostics stay off. Without `ENSHOT_FEED_URL`, `SUFeedURL` is omitted from `Info.plist`, so self-builds do not check the official update feed.
- **Link sharing is off by default:** Without `ENSHOT_SHARE_SERVER`, `ShareServer` is omitted from `Info.plist` and Copy Link stays off in self-builds (the macOS Share… sheet still works). To enable it, deploy your own instance of [cloud/share](cloud/share/README.md) and pass its `https://` origin when building: `ENSHOT_SHARE_SERVER=https://share.example.com ENSHOT_SIGNING_IDENTITY=- ./build.sh` (or with `scripts/build-debug.sh`).
- **Code signing and permissions:** The signing scripts do not silently fall back to ad-hoc signing. Passing `ENSHOT_SIGNING_IDENTITY=-` opts into ad-hoc signing without a certificate, but every rebuild changes the app's signing identity so macOS will ask again for privacy permissions (Screen Recording, Accessibility, Microphone) and Keychain access. To preserve permissions and Keychain access across rebuilds, sign with your own certificate: `ENSHOT_SIGNING_IDENTITY="Your Certificate Name" ./build.sh`.

### Local Tests

```bash
# Run named deterministic regression suites locally (no remote host or accounts needed)
ENSHOT_TEST_ONLY=Observability,AppWindows,Localization,MCP,ImageCompression,WebP,ShareLink,OpenImage,SpokenLabels,EmbeddedCapture zsh Tests/run.sh

# Run the full local regression suite
zsh Tests/run.sh

# Verify standalone NeatShotKit Swift Package
swift build --package-path Packages/NeatShotKit

# Check localization completeness and format specifiers
python3 -B scripts/l10n.py check

# Cloudflare Worker tests and website build (requires Node.js 22+)
(cd cloud/share && npm ci && npm test)
(cd cloud/voice && npm ci && npm test)
(cd website && npm ci && npm run build)
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for contributor guidelines, [SECURITY.md](SECURITY.md) for vulnerability reporting, and [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for vendored/linked third-party notices.

---

## 🎙️ Spoken Labels

With Speak After Each Shape enabled, you can speak a label right after drawing a shape and NeatShot inserts your words as an ordinary text annotation beside it. NeatShot does not save any audio.

- **On-device recognition (default, no API key required):** Requires **macOS 26** with an installed Apple speech model for your language. Audio stays on your Mac.
- **Bring your own Soniox API key (optional):** Open **Settings › Annotation › Spoken Labels** and enter your own Soniox API key:
  - The key is stored in your Mac's **Keychain** (never in `UserDefaults`, logs, or project files).
  - Usage is **billed directly by Soniox to your account**.
  - When you speak a label, voice audio streams **straight from your Mac to Soniox** (never through NeatShot's servers) and returns as text.
- **Removing your API key:** Open **Settings › Annotation › Spoken Labels** and clear/remove the saved Soniox API key. NeatShot deletes it from your Keychain and immediately stops sending voice audio to Soniox (falling back to on-device recognition when available).

---

## ✨ Features

The app UI supports **English, Simplified Chinese, Traditional Chinese, and Japanese**, following your system language by default or selectable in **Settings › General** (takes effect on relaunch).

| Feature | Details |
| --- | --- |
| **Capture modes** | Area, window (preserving rounded corners and transparent shadow), full screen, scrolling capture, OCR text capture, color picker, and step-by-step guide recording; switch via the top mode bar or `Tab` / `⇧Tab`, with 3 / 5 / 10 s delay and optional cursor capture. |
| **Selection & magnifier** | Hover to snap to any window with app name and dimensions; drag to select, fine-tune with 8 handles, nudge pixel-by-pixel with arrow keys, hold `⇧` to lock aspect ratio; 9×9 pixel loupe shows coordinates and HEX/RGB (`C` to copy color, `⇧` to cycle format). |
| **11 annotation tools** | Rectangle `R`, ellipse `E`, arrow `A`, line `L`, pen `P`, highlighter `H`, mosaic `M`, blur `B`, text `T`, step numbers `S`, spotlight `F`; annotations remain selectable, movable, recolorable, copyable, and undoable, with optional spoken labels. |
| **Quick overlay** | Corner card stack after each capture: copy, save, edit, pin, recognize text, beautify, or drag the card straight into Finder, chats, or documents as PNG. Configurable corner and auto-hide delay (pauses on hover). |
| **Editor & beautify** | Editable projects, crop, layer reordering, zoom, and non-destructive beautify backgrounds. `⌘I` inserts an image and `⌘⇧I` captures directly into the active editor (undoable, without extra history entries or clipboard writes). Export/import `.neatshotpreset` files with bundled background images. |
| **Screen recording & video editor** | Record MP4 (H.264 / HEVC, up to 120 fps) or GIF with separate microphone and system audio tracks, camera bubble, click rings, and keystroke overlay; edit with automatic click zooms, redaction masks, cuts/speed-ups, Fit / Fill / Follow-pointer framing, and named presets. |
| **Finder Services** | Select up to 12 images in Finder and choose Annotate, Pin, or Copy Text with NeatShot from the Services menu. |
| **Window switching** | Shows a Dock icon while work windows (editor, history, settings) are open so minimized windows can be restored from the Dock, returning to menu-bar mode once the last work window closes. |
| **Capture history** | Grouped by day in the main window; search by name, OCR text, and QR codes; filter by type, text, annotated, or pinned; rename, copy, copy as file, export, pin, reveal in Finder, drag out, batch delete, and configure retention. |
| **Floating pins** | Float screenshots or clipboard images above other windows: scroll/trackpad zoom (25%–400%), 20%–100% opacity, click-through lock (`⌘L`), hover toolbar, context menu, and centralized management on the Pins page. |
| **OCR & QR codes** | On-device Apple Vision recognition with clickable highlighted text blocks, optional line-break preservation, recognition language picker, and QR cards to copy or open `http(s)` links. |
| **Pixel inspector** | Measurement (rulers, snapping guides, list), color picker (HEX / RGB / HSL, recent colors), and overlay comparison (opacity and difference blend) in physical pixels. |
| **Scrolling capture** | Select a scrolling region and scroll manually or automatically; live HUD preview shows stitched output, per-frame overlap, and 60,000 px progress; retake or manually set overlap on ambiguous frames (`Space` next frame, `Enter` finish, `Esc` cancel). |
| **Step-by-step guides** | Top pill shows timer, step count, pause/resume/finish; captures a screenshot and click marker on each click and titles steps after the clicked UI element (requires Accessibility permission). Reorder, merge, redact, move markers, and export as HTML, Markdown, or PDF. |
| **Phone capture** | Connect an iPhone/iPad via USB or an Android phone with USB debugging and `adb` to view live in a Mac window, take full-resolution screenshots with or without device frames, and record. |
| **Global shortcuts** | Area `⌥Z`, window `⌥⇧Z`, full screen `⌥⌘Z`, scrolling `⌃⌥S`, OCR `⌃⌥T`, record screen `⌃⌥M`, record guide `⌃⌥R`, color picker `⌃⌥C`, pin clipboard `⌃⌥V`, phone capture `⌃⌥P` — all re-recordable in **Settings › Capture & Shortcuts** with conflict warnings. |
| **After-capture actions & saving** | Choose copy, quick overlay, auto-save folder, or open in editor; save as PNG / JPEG / HEIC with `{date}`, `{time}`, `{app}`, `{title}`, `{size}` filename templates. |
| **URL automation** | Off by default; enable in **Settings › Automation** to trigger captures from Shortcuts, Raycast, or scripts via `neatshot://capture?mode=area&then=copy`, `neatshot://ocr`, etc. (legacy `enshot://` links remain supported). |
| **AI assistants (MCP) & CLI** | Built-in MCP server and `neatshot` CLI so Claude Desktop, Claude Code, Cursor, or scripts can capture, OCR, read QR codes, scroll, pin, record, and search history (off by default, see below). |

The menu-bar icon shows elapsed time and step count during guide recording and frame count during scrolling capture; the top of the menu lists your 3 latest captures for quick opening or dragging as PNG.

Captures are stored locally in `~/Library/Application Support/ENShot/Captures/` and guides in `Guides/`. Screen Recording permission is required to capture; auto-scrolling and clicked element names also require Accessibility permission (shown as Device Control & Data Access on macOS 27). The first-run guide explains and checks each permission.

Scrolling capture stitches vertical overlaps and preserves fixed headers/footers once (up to 60,000 px tall and 100 megapixels). Guide recording captures clicks and screen images only — never typed text (up to 200 steps or 256 MB per guide).

---

## 🤖 Use NeatShot with AI Assistants (MCP)

NeatShot includes a built-in [Model Context Protocol](https://modelcontextprotocol.io) server (stdio) so AI assistants can capture the screen and read text directly.

1. Open **Settings › Automation › AI Assistants and Command Line** and turn on **Allow AI assistants and the command line** (off by default). Enable **Allow screen recording from AI assistants** if you also want recording access.
2. Click **Copy Configuration** and paste it into Claude Desktop (`claude_desktop_config.json`), Cursor (`~/.cursor/mcp.json`), or another MCP client:

```json
{"mcpServers":{"neatshot":{"command":"/Applications/NeatShot.app/Contents/MacOS/NeatShot","args":["--mcp"]}}}
```

For Claude Code: `claude mcp add neatshot -- /Applications/NeatShot.app/Contents/MacOS/NeatShot --mcp`.

`NeatShot --mcp` only speaks MCP without opening a UI or capturing directly: it forwards requests over `~/Library/Application Support/ENShot/mcp.sock` (restricted to the current user) to the running NeatShot app, launching it in the background if needed. Screen Recording permission stays with NeatShot rather than your AI assistant, and NeatShot's own windows stay out of shots. NeatShot notifies you the first time each assistant connects.

| Tool | Purpose |
| --- | --- |
| `list_displays` | List displays: id, name, frame (global points from primary top-left), scale, primary flag |
| `list_windows` | List on-screen windows (excluding NeatShot): id, app, title, frame; optional `app` filter |
| `capture_screenshot` | Capture `screen` (optional `display_id`), `window` (`window_id` or `app` + optional `title`; `shadow`), or `region` (`x`, `y`, `width`, `height`); supports `delay_seconds` (0–10), `include_cursor`, `format` (png/jpeg), `max_dimension` (default 1568), `save_to_history` (default true), `copy_to_clipboard` |
| `capture_area_interactive` | Open the capture overlay for the user to pick an area (`timeout_seconds`, default 120) |
| `scrolling_capture` | Auto-scroll a window (`window_id` or `app`) and stitch a scrolling screenshot (`max_seconds`, default 90; requires Accessibility permission) |
| `recognize_text` | On-device Vision OCR on screen, `capture_id`, or `file_path`; optional `include_boxes` |
| `read_qr_codes` | Read QR codes from screen, history capture, or image file |
| `list_recent_captures` | Recent captures with id, date, kind, size, path, and text summary (`limit`, `query`) |
| `get_capture` | Fetch a history capture by id (resized to `max_dimension`) and metadata |
| `pin_image` | Pin a history capture, image file, or clipboard image on screen |
| `open_in_editor` | Open a history capture or image file in the editor |
| `copy_to_clipboard` | Copy a history capture to the clipboard |
| `start_screen_recording` / `stop_screen_recording` | Record screen/window/region (optional mic, system audio, camera, clicks, keys, GIF, max duration); NeatShot's recording frame and controls stay visible |
| `get_recording_status` | Current recording state, elapsed duration, region, and initiator |
| `get_video_edit` | Read a recording's edit parameters, dimensions, duration, and `revision` |
| `set_video_edit` | Partially update edit parameters with optional `expected_revision` guard; syncs open video editors |
| `export_recording` | Export an edited recording as MP4 or GIF to a local file without modifying the original |
| `list_phones` | List USB-connected iPhone, iPad, and USB-debugging Android devices |
| `capture_phone_screenshot` | Capture a connected phone (`device`, `device_frame`, `format`, `max_dimension`, `save_to_history`, `copy_to_clipboard`; iPhone/iPad requires Camera permission) |

Smoke test: `scripts/mcp-smoke.py` (pass `--record` to include screen recording) exercises the MCP tools over stdio.

---

## ⌨️ Use NeatShot from the Command Line

`neatshot` shares the same switch, local socket, and execution engine as MCP: it parses arguments and prints output while the running NeatShot app performs capture, OCR, and recording.

Install via **Settings › Automation › Install Command Line Tool** (links `/usr/local/bin/neatshot` with admin authorization, or `~/.local/bin/neatshot` if declined), or link manually:

```sh
sudo mkdir -p /usr/local/bin && sudo ln -sf '/Applications/NeatShot.app/Contents/MacOS/NeatShot' /usr/local/bin/neatshot
```

You can also invoke it without symlinking: `/Applications/NeatShot.app/Contents/MacOS/NeatShot --cli <command>`.

```sh
neatshot capture screen
neatshot capture window --app Safari -o safari.png
neatshot capture region --rect 0,0,800,600 --format jpg -o shot.jpg --no-history
neatshot capture area --clipboard
neatshot phones
neatshot capture phone --frame -o phone.png
neatshot ocr screen
neatshot ocr invoice.png --json
neatshot qr --capture 8A1F0C2E-…
neatshot scroll --app Safari -o page.png
neatshot record start window --app Keynote --mic --clicks
neatshot record stop -o demo.mp4
neatshot record edit --capture CAPTURE_ID --json
neatshot record edit --capture CAPTURE_ID --set edit.json --if-revision REVISION
neatshot record export --capture CAPTURE_ID -o edited.mp4 --resolution 1080p
neatshot pin --clipboard
neatshot edit shot.png
neatshot history --limit 5 --query invoice --json
neatshot displays && neatshot windows --app Finder
neatshot open settings
```

Every command supports `--help` and `--json`. Exit codes: `0` success, `1` failure/cancelled, `2` invalid arguments, `3` missing permission, `4` disabled in Settings, `5` cannot reach NeatShot. Coordinates are in points from the primary display's top-left corner. `record start/stop/status` additionally requires **Allow screen recording from AI assistants**.

---

## 📦 Download Official Builds

1. Download the latest Universal DMG (Apple Silicon & Intel) from [neatshot.app/download](https://neatshot.app/download/).
2. Open the `.dmg` and drag **`NeatShot.app`** into **`Applications`**.
3. Official builds are signed with a Developer ID and notarized by Apple.
4. On first capture, grant Screen Recording permission in **System Settings › Privacy & Security › Screen & System Audio Recording**.

---

## ⌨️ Keyboard Shortcuts

| Shortcut / Action | Description |
| :--- | :--- |
| `⌥Z` / `⌥⇧Z` / `⌥⌘Z` | Area / Window / Full-screen capture (global, customizable in Settings) |
| `⌃⌥S` / `⌃⌥T` / `⌃⌥M` / `⌃⌥R` / `⌃⌥C` / `⌃⌥V` / `⌃⌥P` | Scrolling capture / OCR / Record screen / Record guide / Color picker / Pin clipboard / Phone capture |
| `Tab` / `⇧Tab` | Switch capture mode in the overlay |
| Click window / Drag | Select window under pointer / Free selection |
| `R E A P H M B T S F` | Switch annotation tools after locking selection |
| `↩` or double-click / `⌘C` | Finish and copy |
| `⌘S` | Save to configured folder |
| `⌘Z` / `⇧⌘Z` | Undo / Redo |
| `Esc` / Right-click | Cancel selection or exit capture |
| `C` / `⇧` (magnifier) | Copy current pixel color / Cycle HEX, RGB, HSL |
| Editor `V` / `C` | Select / Crop |
| Pin `⌘L` / Scroll / `Esc` | Lock click-through / Zoom / Close |

---

## 📄 License

This project is open source under the [MIT License](LICENSE). See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for vendored and linked third-party components and licenses.
