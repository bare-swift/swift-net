// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

// A minimal HTTP/1.1 server built from swift-net and swift-httparse (RFC-0047 N5).
// It proves the stack works end to end; it is not a framework and is not published.

import PackageDescription

let package = Package(
    name: "HTTPHello",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../.."),
        .package(url: "https://github.com/bare-swift/swift-httparse.git", from: "0.1.0")
    ],
    targets: [
        .target(
            name: "HelloServer",
            dependencies: [
                .product(name: "Net", package: "swift-net"),
                .product(name: "HTTPParse", package: "swift-httparse")
            ]
        ),
        .executableTarget(name: "HTTPHello", dependencies: ["HelloServer"]),
        .executableTarget(
            name: "HTTPLoad",
            dependencies: ["HelloServer", .product(name: "Net", package: "swift-net")]
        ),
        .testTarget(name: "HelloServerTests", dependencies: ["HelloServer"])
    ]
)
