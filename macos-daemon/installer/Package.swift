// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AgentPleaseDaemonInstaller",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AgentPleaseDaemonInstaller", targets: ["DaemonInstaller"])
    ],
    targets: [
        .executableTarget(
            name: "DaemonInstaller",
            path: "Sources/DaemonInstaller"
        ),
        .testTarget(
            name: "DaemonInstallerTests",
            dependencies: ["DaemonInstaller"],
            path: "Tests/DaemonInstallerTests"
        )
    ]
)
