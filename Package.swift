// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PixelFocus",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "PixelFocusCore", path: "Sources/PixelFocusCore"),
        .executableTarget(name: "PixelFocus", dependencies: ["PixelFocusCore"], path: "Sources/PixelFocus"),
        .testTarget(name: "PixelFocusCoreTests", dependencies: ["PixelFocusCore"], path: "Tests/PixelFocusCoreTests"),
    ]
)
