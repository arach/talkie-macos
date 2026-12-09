// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "TalkieKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "TalkieCore",
            targets: ["TalkieCore"]),
        .library(
            name: "TalkieMeetingCore",
            targets: ["TalkieMeetingCore"]),
        .library(
            name: "TalkieKit",
            targets: ["TalkieKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/hudsonkit/vox.git", revision: "01d5ecea71bb4364debda600410ae82ab5a5351c"),
    ],
    targets: [
        .target(
            name: "TalkieCore"),
        // The detached meeting recorder's whole world: capture, durability,
        // finalize, and the manifest contract. Deliberately dependency-free so
        // the recorder process links nothing it does not run.
        .target(
            name: "TalkieMeetingCore"),
        .target(
            name: "TalkieKit",
            dependencies: [
                "TalkieCore",
                "TalkieMeetingCore",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "VoxClient", package: "vox"),
            ],
            resources: [
                .copy("Resources/ComposeWebEditor"),
                .copy("Resources/Context"),
                .copy("Resources/Fonts"),
                .copy("Resources/MarkdownStudio"),
            ]),
        .testTarget(
            name: "TalkieKitTests",
            dependencies: [
                "TalkieKit",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]),
    ]
)
