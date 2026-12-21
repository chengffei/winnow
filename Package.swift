// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Winnow",
    platforms: [
        // macOS 26 for Liquid Glass (glass effects, glass button styles, scroll edge effects).
        .macOS(.v26)
    ],
    targets: [
        .target(name: "WinnowCore", path: "Sources/WinnowCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "WinnowApp", dependencies: ["WinnowCore"], path: "Sources/WinnowApp",
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "WinnowCoreTests", dependencies: ["WinnowCore"], path: "Tests/WinnowCoreTests",
                    swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
