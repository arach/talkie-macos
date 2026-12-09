// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MeetingTapSpike",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(
            name: "MeetingTapSpike",
            path: "Sources/MeetingTapSpike",
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/MeetingTapSpike/Info.plist",
                ])
            ]
        )
    ]
)
