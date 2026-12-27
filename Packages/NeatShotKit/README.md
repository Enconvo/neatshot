# NeatShotKit

The capture, annotation, recording, video and recognition code that NeatShot and Enconvo share: screen capture and
the capture overlay, the screenshot editor and its annotations, spoken labels, the quick overlay, pins, scrolling
capture, recording and the video editor, captions, OCR, step tutorials, phone capture, the color picker and pixel
inspector, and capture history.

## How each app builds it

- **NeatShot** compiles these sources straight into its app module, with its own shell in `Sources/`
  (`scripts/build-debug.sh`, `scripts/build-release.sh`, `Tests/run.sh`). Nothing changes for NeatShot's builds,
  checks or releases.
- **Enconvo** uses it as a Swift package, through a copy in `libs/NeatShotKit` of the Enconvo repository that
  `enconvo-scripts/neatshot-kit-sync.mjs` keeps in step with this folder. Change the code here, never in the copy.

`swift build` in this folder checks that the kit stands alone: no file here may use NeatShot's shell (the main window,
Settings window, NeatShot Cloud sharing, the user's Soniox API key, telemetry, the updater, the MCP server). The kit reaches
those through `NeatShotHost` and `ShareHost` (`NeatShotHost.swift`), and spoken labels through
`SpokenLabelController.services`. NeatShot sets them in `Sources/HostHooks.swift` at launch; an app that sets nothing
gets no sharing and on-device speech only.

## What stays out of the kit

- NeatShot Cloud (`ShareCloud.swift`, `Sharing.swift`, `SharingSettings.swift`) and the optional Soniox direct stream
  and key store (`SonioxStream.swift`).
- The runtime checks and diagnostics (`Runtime*.swift`), the MCP server and command line, telemetry, the updater,
  onboarding windows, the main window and the Settings window.
- libcaesium: `ImageCompressor` and `WebPEncoder` use it only when the `CCaesium` module is there (NeatShot);
  without it images leave uncompressed and WebP isn't offered.
