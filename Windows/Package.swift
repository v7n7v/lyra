// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LyraWindows",
    dependencies: [.package(path: "..")],
    targets: [
        .executableTarget(
            name: "LyraWinProbe",
            dependencies: [.product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")],
            path: "Sources/LyraWinProbe"
        ),
        // The app's brain: the Windows port of the Mac StudioViewModel (UI-agnostic).
        .target(
            name: "LyraWinAppModel",
            dependencies: [.product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")],
            path: "Sources/LyraWinAppModel",
            linkerSettings: [.linkedLibrary("advapi32")]
        ),
        // Test helper: a stand-in for LyraAgentA/B.exe that connects to the deck IPC socket and says `ready`.
        .executableTarget(
            name: "LyraWinFakeAgent",
            dependencies: [.product(name: "LyraCore", package: "lyra")],
            path: "Sources/LyraWinFakeAgent"
        ),
        .testTarget(
            name: "LyraWinAppModelTests",
            dependencies: [
                "LyraWinAppModel", "LyraWinFakeAgent",
                .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")
            ],
            path: "Tests/LyraWinAppModelTests"
        )
    ]
)
