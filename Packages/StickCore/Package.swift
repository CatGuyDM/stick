// swift-tools-version: 6.0
// StickCore holds Stick's testable logic: SSH, keys, Slurm parsing and text checks.
// It has no UIKit, so `swift test` runs on the Mac and in CI without a simulator.

import PackageDescription

let package = Package(
    name: "StickCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v15), // Citadel's PTY calls need macOS 15; `swift test` runs on the Mac
    ],
    products: [
        .library(name: "StickCore", targets: ["StickCore"]),
    ],
    dependencies: [
        // Pinned exactly: Citadel is pre-1.0, and its SSH layer comes from a fork (see SECURITY.md).
        .package(url: "https://github.com/orlandos-nl/Citadel.git", exact: "0.12.1"),
        // Citadel's own SSH and networking layers, named here because StickCore uses their
        // types directly: the host key check and the tests' SSH server. Same versions.
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", exact: "0.3.8"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    ],
    targets: [
        .target(
            name: "StickCore",
            dependencies: [
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "StickCoreTests",
            dependencies: [
                "StickCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
            ],
            resources: [.copy("Fixtures")]
        ),
    ]
)
