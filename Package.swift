// swift-tools-version: 6.4
// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PackageDescription

let settings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
]

let package = Package(
    name: "adtc",
    products: [
        .executable(name: "adtc", targets: ["adtc"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pitayaOS/DeviceTreeKit.git", from: "0.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "adtc",
            dependencies: ["DeviceTreeKit"],
            swiftSettings: settings,
        ),
        .testTarget(
            name: "adtcTests",
            dependencies: ["adtc", "DeviceTreeKit"],
            swiftSettings: settings,
        ),
    ]
)
