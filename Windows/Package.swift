// swift-tools-version: 6.0
import PackageDescription

// WebView2 SDK (git-ignored; restore it with Scripts/fetch-webview2.ps1).
let webView2Native = Context.packageDirectory + "/.deps/webview2/build/native"

let package = Package(
    name: "LyraWindows",
    // `name:` pins the identity so product lookups say "lyra" whatever the checkout folder is called (worktrees).
    dependencies: [.package(name: "lyra", path: "..")],
    targets: [
        .executableTarget(
            name: "LyraWinProbe",
            dependencies: [.product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")],
            path: "Sources/LyraWinProbe"
        ),

        // MARK: Streaming helper (WebView2)

        // The plain-C layer over WebView2 + the Win32 message loop.
        .target(
            name: "CLyraWinWebView",
            path: "Sources/CLyraWinWebView",
            cxxSettings: [
                .headerSearchPath("../../.deps/webview2/build/native/include")
            ],
            linkerSettings: [
                .unsafeFlags(["-L", webView2Native + "/x64"]),
                .linkedLibrary("WebView2LoaderStatic"),
                .linkedLibrary("version"),
                .linkedLibrary("advapi32"),
                .linkedLibrary("ole32"),
                .linkedLibrary("shell32"),
                .linkedLibrary("user32")
            ]
        ),
        // The helper's logic (the port of Sources/LyraAgent/main.swift); the executables below are one-liners.
        .target(
            name: "LyraWinAgentCore",
            dependencies: [
                .product(name: "LyraCore", package: "lyra"),
                .product(name: "LyraAgentAdapters", package: "lyra"),
                "CLyraWinWebView"
            ],
            path: "Sources/LyraWinAgentCore"
        ),
        // `--deck A|B` decides the deck (generic name; the app launches LyraAgentA / LyraAgentB).
        .executableTarget(
            name: "LyraWinAgent",
            dependencies: ["LyraWinAgentCore"],
            path: "Sources/LyraWinAgent"
        ),
        // The image names ProcessTree.orphanedDeckHelpers() looks for; the deck defaults to the name's letter.
        .executableTarget(
            name: "LyraAgentA",
            dependencies: ["LyraWinAgentCore"],
            path: "Sources/LyraAgentA"
        ),
        .executableTarget(
            name: "LyraAgentB",
            dependencies: ["LyraWinAgentCore"],
            path: "Sources/LyraAgentB"
        ),
        // Live check: drives a real LyraAgentA through YouTube Music and prints what it reports.
        .executableTarget(
            name: "LyraWinStreamProbe",
            dependencies: [.product(name: "LyraCore", package: "lyra")],
            path: "Sources/LyraWinStreamProbe"
        ),
        .testTarget(
            name: "LyraWinAgentTests",
            dependencies: [
                "LyraWinAgentCore",
                "LyraAgentA",
                .product(name: "LyraCore", package: "lyra")
            ],
            path: "Tests/LyraWinAgentTests"
        )
    ],
    cxxLanguageStandard: .cxx17
)
