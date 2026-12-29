// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PluckCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PluckCore", targets: ["PluckCore"])],
    targets: [
        .target(name: "PluckCore"),
        .executableTarget(name: "replay", dependencies: ["PluckCore"]),
        .executableTarget(name: "pluck3d", dependencies: ["PluckCore"]),
        .testTarget(name: "PluckCoreTests", dependencies: ["PluckCore"]),
    ]
)
