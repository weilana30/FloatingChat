// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FloatingChat",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "FloatingChat", path: "Sources/FloatingChat")
    ]
)
