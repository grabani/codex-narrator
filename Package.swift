// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "CodexNarrator",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "CodexNarrator", targets: ["CodexNarrator"])
    ],
    targets: [
        .executableTarget(
            name: "CodexNarrator",
            path: "Sources/CodexNarrator"
        ),
        .testTarget(
            name: "CodexNarratorTests",
            dependencies: ["CodexNarrator"],
            path: "Tests/CodexNarratorTests"
        )
    ]
)
