// swift-tools-version: 6.0
import PackageDescription

// The Mac app. The shared code lives in the `Core` package (Core/README.md); nothing here builds on Windows.
let package = Package(
    name: "Lyra",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "LyraDSP", targets: ["LyraDSP"]),
        .executable(name: "LyraAgent", targets: ["LyraAgent"]),
        .executable(name: "Lyra", targets: ["LyraApp"])
    ],
    dependencies: [
        .package(path: "Core")
    ],
    targets: [
        .target(
            name: "LyraDSP",
            dependencies: [
                .product(name: "LyraCore", package: "Core"),
                .product(name: "LyraDSPCore", package: "Core")
            ],
            path: "Sources/LyraDSP",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate")
            ]
        ),
        .executableTarget(
            name: "LyraAgent",
            dependencies: [
                .product(name: "LyraCore", package: "Core"),
                .product(name: "LyraDSPCore", package: "Core"),
                .product(name: "LyraStreamingAdapters", package: "Core"),
                "LyraDSP"
            ],
            path: "Sources/LyraAgent",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit")
            ]
        ),
        .executableTarget(
            name: "LyraApp",
            dependencies: [
                .product(name: "LyraCore", package: "Core"),
                .product(name: "LyraStyle", package: "Core"),
                "LyraDSP"
            ],
            path: "Sources/LyraApp",
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("CoreMIDI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate")
            ]
        ),
        .testTarget(
            name: "LyraDSPTests",
            dependencies: [
                .product(name: "LyraCore", package: "Core"),
                .product(name: "LyraDSPCore", package: "Core"),
                .product(name: "LyraStreamingAdapters", package: "Core"),
                "LyraDSP"
            ],
            path: "Tests/LyraDSPTests"
        )
    ]
)
