// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "TalkieEngineCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "talkie-speech-probe", targets: ["TalkieSpeechProbe"]),
        .library(
            name: "TalkieEngineCore",
            targets: ["TalkieEngineCore"]
        ),
    ],
    dependencies: [
        .package(path: "../TalkieKit"),
        // Same revision as TalkieKit's VoxClient pin. VoxEngine runs ASR in-process on the ANE.
        .package(url: "https://github.com/hudsonkit/vox.git", revision: "01d5ecea71bb4364debda600410ae82ab5a5351c"),
    ],
    targets: [
        .target(name: "TalkieGraniteC", exclude: ["vendor/LICENSE-transcribe.txt", "vendor/LICENSE-ggml.txt"], publicHeadersPath: "include"),
        .testTarget(name: "TalkieEngineCoreTests", dependencies: ["TalkieEngineCore", "TalkieKit", .product(name: "VoxCore", package: "vox"), .product(name: "VoxEngine", package: "vox")]),
        .executableTarget(name: "TalkieSpeechProbe", dependencies: ["TalkieKit"], path: "Tools/TalkieSpeechProbe"),
        .target(
            name: "TalkieEngineCore",
            dependencies: [
                "TalkieKit",
                "TalkieGraniteC",
                .product(name: "VoxCore", package: "vox"),
                .product(name: "VoxEngine", package: "vox"),
            ]
        ),
    ]
)
