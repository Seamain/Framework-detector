// swift-tools-version: 6.0
import PackageDescription

// Mirrors the Xcode targets closely enough to run the unit tests without an
// app host: GitHub-hosted macOS runners never complete the app-hosted test
// handshake, so CI runs the same test file through SwiftPM instead.
// The Xcode project stays the source of truth for building the app.
let package = Package(
    name: "FrameworkDetector",
    platforms: [.macOS("26.0")],
    targets: [
        .target(
            name: "Framework_detector",
            path: "Framework detector",
            exclude: [
                "Assets.xcassets",
                "Framework_detectorApp.swift",
                "Localizable.xcstrings",
                "Views",
            ],
            sources: [
                "AppScanner.swift",
                "Models",
                "UpgradeManager.swift",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "Framework_detectorTests",
            dependencies: ["Framework_detector"],
            path: "Framework detectorTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
