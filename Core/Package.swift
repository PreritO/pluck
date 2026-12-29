// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PluckCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PluckCore", targets: ["PluckCore"])],
    targets: [
        // Always optimised: building meshes is 20 times slower without it.
        .target(name: "PluckCore", swiftSettings: [.unsafeFlags(["-O"])]),
        .executableTarget(name: "pluck3d", dependencies: ["PluckCore"]),
        .testTarget(name: "PluckCoreTests", dependencies: ["PluckCore"]),
    ]
)
