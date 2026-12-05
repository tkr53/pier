// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pier",
    platforms: [.macOS("26")],
    products: [
        .library(name: "ComposeKit", targets: ["ComposeKit"]),
        .library(name: "RuntimeKit", targets: ["RuntimeKit"]),
        .library(name: "PierCore", targets: ["PierCore"]),
        .executable(name: "pier", targets: ["pier"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.1"),
        // デーモン(1.7.1)とXPCメッセージ形式を一致させるため完全一致で固定する
        .package(url: "https://github.com/apple/container.git", exact: "1.7.1"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.7.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.10.1"),
    ],
    targets: [
        .target(
            name: "ComposeKit",
            dependencies: [.product(name: "Yams", package: "Yams")]
        ),
        .target(name: "RuntimeKit"),
        .target(name: "PierCore", dependencies: ["ComposeKit", "RuntimeKit"]),
        .target(
            name: "RuntimeXPC",
            dependencies: [
                "RuntimeKit",
                .product(name: "ContainerAPIClient", package: "container"),
                .product(name: "ContainerResource", package: "container"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .executableTarget(
            name: "pier",
            dependencies: [
                "ComposeKit",
                "PierCore",
                "RuntimeXPC",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "ComposeKitTests",
            dependencies: ["ComposeKit"]
        ),
        .testTarget(
            name: "PierCoreTests",
            dependencies: ["PierCore"]
        ),
    ]
)
