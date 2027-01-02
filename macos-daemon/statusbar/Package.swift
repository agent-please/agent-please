// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AgentPleaseDaemonStatus",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AgentPleaseDaemonStatus", targets: ["DaemonStatus"])
    ],
    targets: [
        .executableTarget(
            name: "DaemonStatus",
            path: "Sources/DaemonStatus",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "DaemonStatusTests",
            dependencies: ["DaemonStatus"],
            path: "Tests/DaemonStatusTests"
        )
    ]
)