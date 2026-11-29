// swift-tools-version: 6.0
import PackageDescription

// WebView2 SDK (git-ignored; restore it with Scripts/fetch-webview2.ps1).
let sharedAudioHeaders = Context.packageDirectory + "/../Sources/CLyraWinAudio/include"
let webView2Native = Context.packageDirectory + "/.deps/webview2/build/native"
// Icon + application manifest (PerMonitorV2 DPI, longPathAware, UTF-8 code page, Common Controls v6) + version info,
// compiled from Packaging/Lyra.rc by Scripts/build-resources.ps1 (rc.exe); the .res is committed. Linked into the
// three shipped executables as a plain linker input.
let appResources: [LinkerSetting] = [.unsafeFlags([Context.packageDirectory + "/Packaging/Lyra.res"])]
// The app and the deck helpers are windowed-subsystem programs (no console window, also when started from
// Explorer or by Lyra itself); `main` stays the entry point. stdout/stderr are reattached to a launching shell's
// console by `attachParentConsole()` (LyraWinUI) / `lyra_attach_parent_console()` (CLyraWinWebView).
let guiSubsystem: [LinkerSetting] = [.unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"])]

let package = Package(
    name: "LyraWindows",
    // `name:` pins the identity so product lookups say "lyra" whatever the checkout folder is called (worktrees).
    dependencies: [.package(name: "lyra", path: "..")],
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
        ),

        // MARK: Streaming helper (WebView2)

        // The plain-C layer over WebView2 + the Win32 message loop.
        .target(
            name: "CLyraWinWebView",
            path: "Sources/CLyraWinWebView",
            cxxSettings: [
                .headerSearchPath("../../.deps/webview2/build/native/include"),
                // The cross-process deck-audio ring layout (the one place it is defined; header only).
                .unsafeFlags(["-I", sharedAudioHeaders])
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
        // The reserved command / reply that moves a signed-in session between the deck helpers (Windows only).
        .target(
            name: "LyraWinSessionExport",
            dependencies: [.product(name: "LyraCore", package: "lyra")],
            path: "Sources/LyraWinSessionExport"
        ),
        // The helper's logic (the port of Sources/LyraAgent/main.swift); the executables below are one-liners.
        .target(
            name: "LyraWinAgentCore",
            dependencies: [
                .product(name: "LyraCore", package: "lyra"),
                "LyraWinSessionExport",
                .product(name: "LyraAgentAdapters", package: "lyra"),
                "CLyraWinWebView"
            ],
            path: "Sources/LyraWinAgentCore"
        ),
        // `--deck A|B` decides the deck (generic name; the app launches LyraAgentA / LyraAgentB).
        .executableTarget(
            name: "LyraWinAgent",
            dependencies: ["LyraWinAgentCore"],
            path: "Sources/LyraWinAgent",
            linkerSettings: guiSubsystem
        ),
        // The image names ProcessTree.orphanedDeckHelpers() looks for; the deck defaults to the name's letter.
        .executableTarget(
            name: "LyraAgentA",
            dependencies: ["LyraWinAgentCore"],
            path: "Sources/LyraAgentA",
            linkerSettings: appResources + guiSubsystem
        ),
        .executableTarget(
            name: "LyraAgentB",
            dependencies: ["LyraWinAgentCore"],
            path: "Sources/LyraAgentB",
            linkerSettings: appResources + guiSubsystem
        ),
        // Live check: drives a real LyraAgentA through YouTube Music and prints what it reports.
        .executableTarget(
            name: "LyraWinStreamProbe",
            dependencies: [
                .product(name: "LyraCore", package: "lyra"),
                .product(name: "LyraDSP", package: "lyra")
            ],
            path: "Sources/LyraWinStreamProbe"
        ),
        // Measures the in-page capture latency with a click track (method and numbers: docs/prescan-windows.md).
        .executableTarget(
            name: "LyraWinLatencyProbe",
            dependencies: [
                .product(name: "LyraCore", package: "lyra"),
                .product(name: "LyraDSP", package: "lyra")
            ],
            path: "Sources/LyraWinLatencyProbe"
        ),
        .testTarget(
            name: "LyraWinAgentTests",
            dependencies: [
                "LyraWinAgentCore",
                "LyraAgentA",
                "LyraWinSessionExport",
                .product(name: "LyraCore", package: "lyra"),
                .product(name: "LyraDSP", package: "lyra")
            ],
            path: "Tests/LyraWinAgentTests"
        ),

        // MARK: Platform services (phase P4)

        // WinMM MIDI input (midiIn*), plain C.
        .target(
            name: "CLyraWinMIDI",
            path: "Sources/CLyraWinMIDI",
            publicHeadersPath: "include",
            linkerSettings: [.linkedLibrary("winmm")]
        ),
        .testTarget(
            name: "LyraWinMIDITests",
            dependencies: ["LyraWinAppModel", "CLyraWinMIDI", .product(name: "LyraCore", package: "lyra")],
            path: "Tests/LyraWinMIDITests"
        ),
        // Google Cast native layer: DnsServiceBrowse discovery, WinSock sockets, Schannel TLS client (C++, plain-C header).
        .target(
            name: "CLyraWinCast",
            path: "Sources/CLyraWinCast",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("ws2_32"), .linkedLibrary("dnsapi"), .linkedLibrary("secur32"),
                .linkedLibrary("crypt32"), .linkedLibrary("iphlpapi"), .linkedLibrary("advapi32"), .linkedLibrary("winmm")
            ]
        ),
        // The Windows port of GoogleCastManager (Cast V2 control session, local WAV stream server, discovery).
        .target(
            name: "LyraWinCast",
            dependencies: ["CLyraWinCast", .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")],
            path: "Sources/LyraWinCast"
        ),
        .testTarget(
            name: "LyraWinCastTests",
            dependencies: ["LyraWinCast", "CLyraWinCast", .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")],
            path: "Tests/LyraWinCastTests"
        ),

        // MARK: App model

        // The app's brain: the Windows port of the Mac StudioViewModel (UI-agnostic).
        .target(
            name: "LyraWinAppModel",
            dependencies: [
                .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra"),
                "CLyraWinMIDI", "LyraWinCast", "CLyraWinWebView", "LyraWinSessionExport"
            ],
            path: "Sources/LyraWinAppModel",
            linkerSettings: [.linkedLibrary("advapi32")]
        ),
        // Test helper: a stand-in for LyraAgentA/B.exe that connects to the deck IPC socket and says `ready`.
        .executableTarget(
            name: "LyraWinFakeAgent",
            dependencies: [.product(name: "LyraCore", package: "lyra"), "LyraWinSessionExport"],
            path: "Sources/LyraWinFakeAgent"
        ),
        .testTarget(
            name: "LyraWinAppModelTests",
            dependencies: [
                "LyraWinAppModel", "LyraWinFakeAgent", "LyraWinSessionExport",
                .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")
            ],
            path: "Tests/LyraWinAppModelTests"
        ),

        // MARK: The app

        // The console: every region of the window, bound to StudioViewModel (spec: Windows/docs/ui-spec.md).
        .target(
            name: "LyraWinConsole",
            dependencies: ["LyraWinUI", "LyraWinAppModel", .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")],
            path: "Sources/LyraWinConsole"
        ),
        // Lyra.exe for Windows.
        .executableTarget(
            name: "LyraWin",
            dependencies: ["LyraWinConsole", "LyraWinUI", "LyraWinAppModel"],
            path: "Sources/LyraWin",
            linkerSettings: appResources + guiSubsystem
        ),
        // Live check (phase P2 done criterion): a YouTube Music track on a streaming deck and Autopilot transitions
        // between it and a local track, in the real model + helper + tap + engine stack. Plays audio.
        .executableTarget(
            name: "LyraWinStreamMixCheck",
            dependencies: [
                "LyraWinAppModel", "LyraAgentA", "LyraAgentB",
                .product(name: "LyraCore", package: "lyra"), .product(name: "LyraDSP", package: "lyra")
            ],
            path: "Sources/LyraWinStreamMixCheck"
        ),
        .testTarget(
            name: "LyraWinConsoleTests",
            dependencies: ["LyraWinConsole", "LyraWinUI", "LyraWinAppModel", .product(name: "LyraCore", package: "lyra")],
            path: "Tests/LyraWinConsoleTests"
        )
    ],
    cxxLanguageStandard: .cxx17
)
