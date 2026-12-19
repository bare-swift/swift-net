// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import PackageDescription

let package = Package(
    name: "swift-net",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Net", targets: ["Net"])
    ],
    dependencies: [
        .package(url: "https://github.com/bare-swift/swift-poll.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-bytes.git", from: "1.0.0"),
        .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.4.0")
    ],
    targets: [
        .target(
            name: "Net",
            dependencies: [
                .product(name: "Poll", package: "swift-poll"),
                .product(name: "Bytes", package: "swift-bytes")
            ]
        ),
        .testTarget(
            name: "NetTests",
            dependencies: ["Net"]
        )
    ]
)
