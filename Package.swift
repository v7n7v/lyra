// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GlassDeck",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "GlassDeckCore", targets: ["GlassDeckCore"]),
        .library(name: "GlassDeckDSP", targets: ["GlassDeckDSP"]),
        .executable(name: "GlassDeckAgent", targets: ["GlassDeckAgent"]),
        .executable(name: "GlassDeckApp", targets: ["GlassDeckApp"])
    ],
    targets: [
        .target(
            name: "GlassDeckCore",
            path: "Sources/GlassDeckCore"
        ),
        .target(
            name: "GlassDeckDSP",
            dependencies: ["GlassDeckCore"],
            path: "Sources/GlassDeckDSP",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate")
            ]
        ),
        .executableTarget(
            name: "GlassDeckAgent",
            dependencies: ["GlassDeckCore"],
            path: "Sources/GlassDeckAgent",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit")
            ]
        ),
        .executableTarget(
            name: "GlassDeckApp",
            dependencies: ["GlassDeckCore", "GlassDeckDSP"],
            path: "Sources/GlassDeckApp",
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
            name: "GlassDeckDSPTests",
            dependencies: ["GlassDeckCore", "GlassDeckDSP"],
            path: "Tests/GlassDeckDSPTests"
        )
    ]
)
