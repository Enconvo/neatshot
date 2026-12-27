// swift-tools-version: 6.0
import PackageDescription

// A small bridge keeps the app's existing swiftc build and vendor SDK dependencies separate.
let package = Package(
    name: "NeatShotTelemetry",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeatShotTelemetry", type: .dynamic, targets: ["NeatShotTelemetry"])],
    dependencies: [
        .package(url: "https://github.com/PostHog/posthog-ios.git", exact: "3.93.1")
    ],
    targets: [
        // Official static SDK and checksum from sentry-cocoa 9.32.0's Package.swift.
        // Referencing only this artifact avoids downloading every unrelated Sentry platform variant.
        .binaryTarget(name: "Sentry", url: "https://github.com/getsentry/sentry-cocoa/releases/download/9.32.0/Sentry.xcframework.zip",
                      checksum: "ae8864b653ede36cea934552348941b92f6dcd5d7e94c3227d8a9bb168256bcc"),
        .target(name: "NeatShotTelemetry", dependencies: [
        .product(name: "PostHog", package: "posthog-ios"),
        "Sentry"
    ], swiftSettings: [.unsafeFlags(["-enable-library-evolution"])],
       linkerSettings: [.linkedLibrary("c++"), .unsafeFlags(["-Xlinker", "-ObjC"])])],
    swiftLanguageModes: [.v5]
)
