// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HelmrCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HelmrCore", targets: ["HelmrCore"]),
        .library(name: "HelmrUI", targets: ["HelmrUI"]),
    ],
    targets: [
        // The isolated runners' Containerfile. Xcode copies the resource bundle into the app.
        .target(name: "HelmrCore", resources: [.copy("Resources/Containerfile")]),
        .target(name: "HelmrUI", dependencies: ["HelmrCore"]),
        // Fakes shared by both test targets. Not part of any product, so the app never links it.
        .target(name: "HelmrTestSupport", dependencies: ["HelmrCore"]),
        .testTarget(name: "HelmrCoreTests", dependencies: ["HelmrCore", "HelmrTestSupport"]),
        .testTarget(name: "HelmrUITests", dependencies: ["HelmrUI", "HelmrCore", "HelmrTestSupport"]),
        // Measures the idle budgets headless against in-process fakes. Not part of any product.
        .executableTarget(name: "helmr-bench", dependencies: ["HelmrCore", "HelmrUI"]),
    ]
)
