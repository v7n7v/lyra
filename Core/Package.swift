// swift-tools-version: 6.0
import PackageDescription

// The code both apps share (see Core/README.md). The Mac app (the root Package.swift) and the Windows app
// (Windows/Package.swift) each depend on this package by path; neither is referenced from here.
let package = Package(
    name: "Core",
    platforms: [
        // A minimum for macOS only; other systems (Windows) are not restricted.
        .macOS("26.0")
    ],
    products: [
        .library(name: "LyraCore", targets: ["LyraCore"]),
        .library(name: "LyraDSPCore", targets: ["LyraDSPCore"]),
        .library(name: "LyraStyle", targets: ["LyraStyle"]),
        .library(name: "LyraStreamingAdapters", targets: ["LyraStreamingAdapters"])
    ],
    targets: [
        .target(
            name: "LyraCore",
            path: "Sources/LyraCore"
        ),
        .target(
            name: "LyraDSPCore",
            dependencies: ["LyraCore"],
            path: "Sources/LyraDSPCore",
            linkerSettings: [
                .linkedFramework("Accelerate", .when(platforms: [.macOS]))
            ]
        ),
        .target(
            name: "LyraStyle",
            path: "Sources/LyraStyle"
        ),
        .target(
            name: "LyraStreamingAdapters",
            dependencies: ["LyraCore"],
            path: "Sources/LyraStreamingAdapters"
        ),
        .testTarget(
            name: "LyraCoreTests",
            dependencies: ["LyraCore"],
            path: "Tests/LyraCoreTests"
        ),
        .testTarget(
            name: "LyraDSPCoreTests",
            dependencies: ["LyraCore", "LyraDSPCore"],
            path: "Tests/LyraDSPCoreTests"
        )
    ]
)
