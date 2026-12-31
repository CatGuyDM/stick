// swift-tools-version: 6.0
// StickCore holds Stick's testable logic: SSH, keys, Slurm parsing and text checks.
// It has no UIKit, so `swift test` runs on the Mac and in CI without a simulator.

import PackageDescription

let package = Package(
    name: "StickCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14), // Citadel's minimum; `swift test` runs on the Mac
    ],
    products: [
        .library(name: "StickCore", targets: ["StickCore"]),
    ],
    dependencies: [
        // Pinned exactly: Citadel is pre-1.0, and its SSH layer comes from a fork (see SECURITY.md).
        .package(url: "https://github.com/orlandos-nl/Citadel.git", exact: "0.12.1"),
    ],
    targets: [
        .target(
            name: "StickCore",
            dependencies: [
                .product(name: "Citadel", package: "Citadel"),
            ]
        ),
        .testTarget(
            name: "StickCoreTests",
            dependencies: ["StickCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
