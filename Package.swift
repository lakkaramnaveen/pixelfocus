// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PixelFocus",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "PixelFocus", path: "Sources/PixelFocus")
    ]
)
