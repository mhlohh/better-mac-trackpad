// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BetterMacTrackpad",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "EdgeGestureCore",
            targets: ["EdgeGestureCore"]
        ),
        .executable(
            name: "BetterMacTrackpad",
            targets: ["BetterMacTrackpad"]
        )
    ],
    targets: [
        .target(
            name: "EdgeGestureCore",
            path: "Sources/EdgeGestureCore"
        ),
        .executableTarget(
            name: "BetterMacTrackpad",
            dependencies: ["EdgeGestureCore"],
            path: "Sources/BetterMacTrackpad",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation")
            ]
        ),
        .testTarget(
            name: "EdgeGestureCoreTests",
            dependencies: ["EdgeGestureCore"],
            path: "Tests/EdgeGestureCoreTests"
        )
    ]
)
