// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "AgentPleaseFeature",
    platforms: [.iOS("27.0"), .macOS("26.6"), .visionOS("26.6")],
    products: [
        .library(name: "AgentPleaseFeature", targets: ["AgentPleaseFeature"]),
        .library(
            name: "AgentPleaseLiveActivity",
            targets: ["AgentPleaseLiveActivity"]
        ),
    ],
    dependencies: [
        .package(path: "../swift-shared-packages/apple-transport"),
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.14.4"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.4.0"),
        .package(url: "https://github.com/awslabs/aws-sdk-swift", from: "1.8.55"),
        .package(url: "https://github.com/stasel/WebRTC", from: "158.0.0"),
    ],
    targets: [
        .target(
            name: "AgentPleaseFeature",
            dependencies: [
                "AgentPleaseLiveActivity",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "AWSBedrockRuntime", package: "aws-sdk-swift"),
                .product(name: "AWSSDKIdentity", package: "aws-sdk-swift"),
                .product(name: "WebRTC", package: "WebRTC"),
                .product(name: "WebRTCTransport", package: "apple-transport"),
            ],
            exclude: [
                "App/Tests",
                "Routes/Auth/Tests",
                "Routes/Billing/Tests",
                "Routes/Devices/Tests",
                "Routes/Live/Tests",
                "Routes/RemoteAgent/Tests",
                "Routes/Settings/Tests",
            ],
            resources: [.process("Resources")],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        .target(
            name: "AgentPleaseLiveActivity",
            path: "Sources/AgentPleaseLiveActivity"
        ),
        .testTarget(
            name: "AgentPleaseFeatureAuthTests",
            dependencies: ["AgentPleaseFeature"],
            path: "Sources/AgentPleaseFeature/Routes/Auth/Tests"
        ),
        .testTarget(
            name: "AgentPleaseFeatureLiveTests",
            dependencies: ["AgentPleaseFeature"],
            path: "Sources/AgentPleaseFeature/Routes/Live/Tests"
        ),
        .testTarget(
            name: "AgentPleaseFeatureRemoteAgentTests",
            dependencies: [
                "AgentPleaseFeature",
                .product(name: "WebRTCTransport", package: "apple-transport"),
            ],
            path: "Sources/AgentPleaseFeature/Routes/RemoteAgent/Tests"
        ),
        .testTarget(
            name: "AgentPleaseFeatureSettingsTests",
            dependencies: ["AgentPleaseFeature"],
            path: "Sources/AgentPleaseFeature/Routes/Settings/Tests"
        ),
        .testTarget(
            name: "AgentPleaseFeatureBillingTests",
            dependencies: ["AgentPleaseFeature"],
            path: "Sources/AgentPleaseFeature/Routes/Billing/Tests"
        ),
        .testTarget(
            name: "AgentPleaseFeatureAppTests",
            dependencies: ["AgentPleaseFeature"],
            path: "Sources/AgentPleaseFeature/App/Tests"
        ),
        .testTarget(
            name: "AgentPleaseFeatureDevicesTests",
            dependencies: ["AgentPleaseFeature"],
            path: "Sources/AgentPleaseFeature/Routes/Devices/Tests"
        ),
    ]
)