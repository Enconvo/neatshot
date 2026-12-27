// swift-tools-version:5.9
// NeatShotKit: the capture, annotation, recording, video and recognition code NeatShot and Enconvo share.
// NeatShot compiles these sources into its own module (scripts/build-*.sh), so nothing here may use the app shell
// in Sources/; `swift build` here checks that. Enconvo uses the package through a vendored copy in libs/NeatShotKit,
// kept in step with enconvo-scripts/neatshot-kit-sync.mjs (see README.md).
import PackageDescription

let package = Package(
    name: "NeatShotKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeatShotKit", targets: ["NeatShotKit"])],
    targets: [
        .target(
            name: "NeatShotKit",
            path: "Sources/NeatShotKit",
            // NeatShot's own strings (links to Resources/Localization; the vendored copy in Enconvo holds the files):
            // `L()` reads them from `Bundle.module` when a host builds the package.
            resources: [.process("Resources")],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"), .linkedFramework("Vision"), .linkedFramework("AVFoundation"),
                .linkedFramework("CoreImage"), .linkedFramework("Carbon"), .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
