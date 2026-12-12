// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pier",
    defaultLocalization: "en",
    platforms: [.macOS("26")],
    products: [
        .library(name: "ComposeKit", targets: ["ComposeKit"]),
        .library(name: "RuntimeKit", targets: ["RuntimeKit"]),
        .library(name: "PierCore", targets: ["PierCore"]),
        .library(name: "PierMCP", targets: ["PierMCP"]),
        .library(name: "PierDashboard", targets: ["PierDashboard"]),
        .executable(name: "pier", targets: ["pier"]),
        .executable(name: "PierApp", targets: ["PierApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.1"),
        // デーモン(1.7.1)とXPCメッセージ形式を一致させるため完全一致で固定する
        .package(url: "https://github.com/apple/container.git", exact: "1.7.1"),
        // apple/container 1.7.1 が固定している版に合わせる（イメージ参照の解釈を取得側と一致させるため）
        .package(url: "https://github.com/apple/containerization.git", exact: "0.54.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.7.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.10.1"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1"),
    ],
    targets: [
        .executableTarget(
            name: "PierApp",
            dependencies: ["PierCore", "PierDashboard", "RuntimeKit", "RuntimeXPC"]
        ),
        .target(name: "PierLocalization", resources: [.process("Resources")]),
        .target(
            name: "ComposeKit",
            dependencies: ["PierLocalization", .product(name: "Yams", package: "Yams")]
        ),
        .target(name: "RuntimeKit"),
        .target(name: "PierCore", dependencies: ["ComposeKit", "PierLocalization", "RuntimeKit"]),
        .target(
            name: "RuntimeXPC",
            dependencies: [
                "RuntimeKit",
                .product(name: "ContainerAPIClient", package: "container"),
                .product(name: "ContainerResource", package: "container"),
                .product(name: "ContainerXPC", package: "container"),
                .product(name: "ContainerizationOCI", package: "containerization"),
                .product(name: "ContainerizationExtras", package: "containerization"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .target(
            name: "PierMCP",
            dependencies: [
                "ComposeKit",
                "PierCore",
                "RuntimeKit",
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        .target(name: "PierDashboard", dependencies: ["PierCore", "PierLocalization", "RuntimeKit"]),
        .executableTarget(
            name: "pier",
            dependencies: [
                "ComposeKit",
                "PierCore",
                "PierLocalization",
                "PierMCP",
                "RuntimeXPC",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        .testTarget(
            name: "PierLocalizationTests",
            dependencies: ["PierLocalization"]
        ),
        .testTarget(
            name: "ComposeKitTests",
            dependencies: ["ComposeKit"]
        ),
        .testTarget(
            name: "RuntimeKitTests",
            dependencies: ["RuntimeKit"]
        ),
        .testTarget(
            name: "PierCoreTests",
            dependencies: ["PierCore"]
        ),
        .testTarget(
            name: "PierDashboardTests",
            dependencies: ["PierDashboard"]
        ),
        .testTarget(
            name: "PierMCPTests",
            dependencies: ["PierMCP", .product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "RuntimeXPCTests",
            dependencies: ["RuntimeXPC"]
        ),
    ]
)
