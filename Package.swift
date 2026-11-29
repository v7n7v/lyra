// swift-tools-version: 6.0
import PackageDescription

#if os(Windows)
// Windows port: the portable core, the WASAPI / Media Foundation layer, and their tests.
let package = Package(
    name: "Lyra",
    products: [
        .library(name: "LyraCore", targets: ["LyraCore"]),
        .library(name: "LyraDSP", targets: ["LyraDSP"]),
        // The streaming helper's service adapters (pure Foundation + LyraCore). The Windows helper
        // (Windows/Sources/LyraWinAgentCore) reuses them unchanged; at the package split they move into Core.
        .library(name: "LyraAgentAdapters", targets: ["LyraAgentAdapters"])
    ],
    targets: [
        .target(
            name: "LyraCore",
            path: "Sources/LyraCore"
        ),
        .target(
            name: "LyraAgentAdapters",
            dependencies: ["LyraCore"],
            path: "Sources/LyraAgent",
            exclude: ["main.swift"]
        ),
        .target(
            name: "LyraDSP",
            dependencies: ["LyraCore", "CLyraWinAudio"],
            path: "Sources/LyraDSP",
            // Google Cast arrives in phase P4; the Windows versions of the device manager and the process
            // tap live in Sources/LyraDSP/Windows.
            exclude: ["AudioDeviceManager.swift", "ProcessTapCapture.swift", "GoogleCastManager.swift"]
        ),
        // Plays a quiet sine for N seconds; the process-tap tests capture its audio.
        .executableTarget(
            name: "LyraWinToneHelper",
            dependencies: ["CLyraWinAudio"],
            path: "Sources/LyraWinToneHelper"
        ),
        .executableTarget(
            name: "LyraWinMixCheck",
            dependencies: ["LyraDSP", "LyraCore"],
            path: "Sources/LyraWinMixCheck"
        ),
        .target(
            name: "CLyraWinAudio",
            path: "Sources/CLyraWinAudio",
            linkerSettings: [
                .linkedLibrary("ole32"),
                .linkedLibrary("mfplat"),
                .linkedLibrary("mfreadwrite"),
                .linkedLibrary("mfuuid"),
                .linkedLibrary("avrt"),
                .linkedLibrary("mmdevapi"),
                .linkedLibrary("propsys"),
                .linkedLibrary("shell32")
            ]
        ),
        .testTarget(
            name: "LyraCoreTests",
            dependencies: ["LyraCore"],
            path: "Tests/LyraCoreTests"
        ),
        .testTarget(
            name: "LyraDSPTests",
            dependencies: ["LyraCore", "LyraDSP"],
            path: "Tests/LyraDSPTests",
            exclude: [
                // Darwin sockets; Windows IPC is covered by LyraCoreTests.
                "IPCHardeningTests.swift",
                // JavaScriptCore + LyraAgent (phase P2).
                "StreamAdaptersTests.swift",
                // LyraCore-only tests waiting for a Mac-side move to LyraCoreTests.
                "AIDJFakes.swift",
                "AIDJGenreHarnessTests.swift",
                "AIDJLiveStripTests.swift",
                "AIDJSessionTests.swift",
                "CrateCSSTests.swift"
            ]
        ),
        // Test-only Media Foundation encoder / tag-writer helpers; linked by LyraWinAudioTests only.
        .target(
            name: "CLyraWinAudioTestSupport",
            path: "Sources/CLyraWinAudioTestSupport",
            linkerSettings: [
                .linkedLibrary("ole32"),
                .linkedLibrary("mfplat"),
                .linkedLibrary("mfreadwrite"),
                .linkedLibrary("mfuuid"),
                .linkedLibrary("propsys"),
                .linkedLibrary("shell32")
            ]
        ),
        .testTarget(
            name: "LyraWinDSPTests",
            dependencies: ["LyraDSP", "LyraCore", "CLyraWinAudio", "CLyraWinAudioTestSupport", "LyraWinToneHelper"],
            path: "Tests/LyraWinDSPTests"
        ),
        .testTarget(
            name: "LyraWinAudioTests",
            dependencies: ["CLyraWinAudio", "CLyraWinAudioTestSupport", "LyraWinToneHelper"],
            path: "Tests/LyraWinAudioTests"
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
