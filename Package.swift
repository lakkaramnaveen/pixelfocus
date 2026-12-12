// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "PixelFocus",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "PixelFocusCore", path: "Sources/PixelFocusCore",
                swiftSettings: [.swiftLanguageMode(.v5)]),
        // An AppKit app: everything runs on the main thread unless marked otherwise (the few
        // background parts are `nonisolated`). Swift 6.2's default actor isolation.
        .executableTarget(name: "PixelFocus", dependencies: ["PixelFocusCore"], path: "Sources/PixelFocus",
                          swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self)]),
        .testTarget(name: "PixelFocusCoreTests", dependencies: ["PixelFocusCore"], path: "Tests/PixelFocusCoreTests",
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
