// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LyraWindows",
    dependencies: [.package(path: "..")],
    targets: [
        // Win32 + DirectComposition + D3D11 + Direct2D 1.1 + DirectWrite host (C++ implementation, plain C header).
        .target(
            name: "CLyraWinUI",
            path: "Sources/CLyraWinUI",
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-std=c++17"])],
            linkerSettings: [
                .linkedLibrary("d3d11"), .linkedLibrary("dxgi"), .linkedLibrary("d2d1"), .linkedLibrary("dwrite"),
                .linkedLibrary("dcomp"), .linkedLibrary("user32"), .linkedLibrary("gdi32"), .linkedLibrary("ole32"),
                .linkedLibrary("shcore"), .linkedLibrary("imm32"), .linkedLibrary("dwmapi"), .linkedLibrary("windowscodecs"),
                .linkedLibrary("uuid")
            ]
        ),
        // Retained-mode UI toolkit over the C layer.
        .target(
            name: "LyraWinUI",
            dependencies: ["CLyraWinUI"],
            path: "Sources/LyraWinUI"
        ),
        .executableTarget(
            name: "LyraWinUIGallery",
            dependencies: ["LyraWinUI", "CLyraWinUI"],
            path: "Sources/LyraWinUIGallery"
        ),
        .testTarget(
            name: "LyraWinUITests",
            dependencies: ["LyraWinUI", "CLyraWinUI"],
            path: "Tests/LyraWinUITests"
        )
    ]
)
