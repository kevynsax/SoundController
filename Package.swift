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
            name: "SoundControllerKit",
            path: "Sources/SoundControllerKit"
        ),
        .executableTarget(
            name: "SoundController",
            dependencies: ["SoundControllerKit"],
            path: "Sources/SoundController"
        )
    ]
)
