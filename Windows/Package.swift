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
        )
    ]
)