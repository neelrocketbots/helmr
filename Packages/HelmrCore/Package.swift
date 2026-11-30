// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HelmrCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "HelmrCore", targets: ["HelmrCore"])],
    targets: [
        .target(name: "HelmrCore"),
        .testTarget(name: "HelmrCoreTests", dependencies: ["HelmrCore"]),
    ]
)
