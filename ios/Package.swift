// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "MixFlowCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v12),
    ],
    products: [
        .library(name: "MixFlowCore", targets: ["MixFlowCore"]),
    ],
    targets: [
        .target(name: "MixFlowCore", path: "Sources/MixFlowCore"),
        .testTarget(name: "MixFlowCoreTests", dependencies: ["MixFlowCore"], path: "Tests/MixFlowCoreTests"),
    ]
)
