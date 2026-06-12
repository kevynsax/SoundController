// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SoundTarget",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "SoundTargetKit", targets: ["SoundTargetKit"])
    ],
    targets: [
        .target(
            name: "SoundTargetKit",
            path: "Sources/SoundTargetKit"
        ),
        .executableTarget(
            name: "SoundTarget",
            dependencies: ["SoundTargetKit"],
            path: "Sources/SoundTarget"
        )
    ]
)
