// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TrackFlow",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TrackFlow", targets: ["TrackFlow"]),
        .executable(name: "trackflow-cli", targets: ["trackflow-cli"]),
        .executable(name: "trackflow-mcp", targets: ["trackflow-mcp"]),
        .library(name: "TrackFlowCore", targets: ["TrackFlowCore"]),
    ],
    targets: [
        .target(name: "TrackFlowCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "TrackFlow", dependencies: ["TrackFlowCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "trackflow-cli", dependencies: ["TrackFlowCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "trackflow-mcp", dependencies: ["TrackFlowCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "TrackFlowCoreTests", dependencies: ["TrackFlowCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
