// swift-tools-version: 6.2
// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi

import PackageDescription

let package = Package(
    name: "spfk-audio-hardware",
    platforms: [.macOS(.v13),],
    products: [
        .library(
            name: "SPFKAudioHardware",
            targets: ["SPFKAudioHardware",]
        ),
        .library(
            name: "SPFKAudioHardwareTesting",
            targets: ["SPFKAudioHardwareTesting",]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/ryanfrancesconi/spfk-base", from: "1.2.2"),
        .package(url: "https://github.com/ryanfrancesconi/spfk-testing", from: "1.1.0"),
        .package(url: "https://github.com/apple/swift-numerics", from: "1.1.1"),
    ],
    targets: [
        .target(
            name: "SPFKAudioHardware",
            dependencies: [
                .product(name: "SPFKBase", package: "spfk-base"),
            ]
        ),
        .target(
            name: "SPFKAudioHardwareTesting",
            dependencies: [
                .targetItem(name: "SPFKAudioHardware", condition: nil),
            ]
        ),
        .testTarget(
            name: "SPFKAudioHardwareTests",
            dependencies: [
                .targetItem(name: "SPFKAudioHardware", condition: nil),
                .targetItem(name: "SPFKAudioHardwareTesting", condition: nil),
                .product(name: "SPFKBaseTesting", package: "spfk-base"),
                .product(name: "SPFKTesting", package: "spfk-testing"),
                .product(name: "Numerics", package: "swift-numerics"),
            ]
        ),
    ]
)
