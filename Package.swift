// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Hourglass",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Hourglass", path: "Sources/Hourglass")
    ]
)
