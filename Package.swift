// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SoundController",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "SoundControllerKit", targets: ["SoundControllerKit"])
    ],
    targets: [
        .target(
            name: "SoundControllerANC",
            path: "Sources/SoundControllerANC",
            exclude: ["bypass.c"],
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "SoundControllerKit",
            dependencies: [],
            path: "Sources/SoundControllerKit",
            linkerSettings: [
                .linkedFramework("IOBluetooth")
            ]
        ),
        .executableTarget(
            name: "SoundControllerANCHelper",
            dependencies: ["SoundControllerANC"],
            path: "Sources/SoundControllerANCHelper"
        ),
        .executableTarget(
            name: "SoundControllerSonyHelper",
            path: "Sources/SoundControllerSonyHelper",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "SoundControllerBoseHelper",
            path: "Sources/SoundControllerBoseHelper",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "SoundController",
            dependencies: ["SoundControllerKit"],
            path: "Sources/SoundController",
            exclude: ["SoundTargetApp.swift.tmp"]
        )
    ]
)
