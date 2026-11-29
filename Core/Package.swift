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
        .library(name: "LyraCore", targets: ["LyraCore"])
    ],
    targets: [
        .target(
            name: "LyraCore",
            path: "Sources/LyraCore"
        ),
        .testTarget(
            name: "LyraCoreTests",
            dependencies: ["LyraCore"],
            path: "Tests/LyraCoreTests"
        )
    ]
)
