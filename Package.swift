// swift-tools-version:6.0
// SPDX-License-Identifier: GPL-2.0-or-later

import PackageDescription

let package = Package(
    name: "exponential-swift-server",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "ExponentialSwiftServer", targets: ["ExponentialSwiftServer"]),
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", from: "4.106.0"),
        .package(url: "https://github.com/vapor/leaf.git", from: "4.4.0"),
        .package(url: "https://github.com/vapor/redis.git", from: "4.11.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/se7enxweb/exponentialcms-client-swift.git", from: "0.0.2"),
    ],
    targets: [
        .executableTarget(
            name: "ExponentialSwiftServer",
            dependencies: [
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Leaf", package: "leaf"),
                .product(name: "Redis", package: "redis"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ExponentialClient", package: "exponentialcms-client-swift"),
            ],
            path: "Sources/ExponentialSwiftServer"
        ),
        .testTarget(
            name: "AppTests",
            dependencies: [
                .target(name: "ExponentialSwiftServer"),
                .product(name: "XCTVapor", package: "vapor"),
                .product(name: "Redis", package: "redis"),
            ],
            path: "Tests/AppTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
