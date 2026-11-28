// swift-tools-version: 6.0
import PackageDescription

#if os(Windows)
// Windows port (phase P0): only the portable core and its tests are declared.
let package = Package(
    name: "Lyra",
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
#else
let package = Package(
    name: "Lyra",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "LyraCore", targets: ["LyraCore"]),
        .library(name: "LyraDSP", targets: ["LyraDSP"]),
        .executable(name: "LyraAgent", targets: ["LyraAgent"]),
        .executable(name: "Lyra", targets: ["LyraApp"])
    ],
    targets: [
        .target(
            name: "LyraCore",
            path: "Sources/LyraCore"
        ),
        .target(
            name: "LyraDSP",
            dependencies: ["LyraCore"],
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
            dependencies: ["LyraCore"],
            path: "Sources/LyraAgent",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit")
            ]
        ),
        .executableTarget(
            name: "LyraApp",
            dependencies: ["LyraCore", "LyraDSP"],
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
            dependencies: ["LyraCore", "LyraDSP", "LyraAgent"],
            path: "Tests/LyraDSPTests"
        ),
        .testTarget(
            name: "LyraCoreTests",
            dependencies: ["LyraCore"],
            path: "Tests/LyraCoreTests"
        )
    ]
)
#endif
