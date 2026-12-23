// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DevDeck",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DevDeckCore"),
        .executableTarget(name: "DevDeck", dependencies: ["DevDeckCore"]),
        .testTarget(name: "DevDeckCoreTests", dependencies: ["DevDeckCore"]),
    ]
)
