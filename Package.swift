// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VEdit",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "VEdit",
            path: "Sources/VEdit"
        ),
        .testTarget(
            name: "VEditTests",
            dependencies: ["VEdit"],
            path: "Tests/VEditTests"
        ),
    ]
)
