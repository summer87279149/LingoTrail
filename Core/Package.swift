// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LingoTrailCore",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [
        .library(name: "TrailFeatures", targets: ["TrailFeatures"]),
    ],
    dependencies: [
        .package(url: "https://github.com/microsoft/SwiftStreamingMarkdown", revision: "21893c1c1de34676df96adf68b82bf675445afbe"),
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture", exact: "1.26.2"),
    ],
    targets: [
        .target(name: "TrailDomain"),
        .target(name: "TrailData", dependencies: ["TrailDomain"]),
        .target(name: "TrailFeatures", dependencies: [
            "TrailDomain", "TrailData",
            .product(name: "SwiftStreamingMarkdown", package: "SwiftStreamingMarkdown", condition: .when(platforms: [.iOS])),
            .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
        ]),
        .testTarget(name: "TrailCoreTests", dependencies: [
            "TrailDomain", "TrailData", "TrailFeatures",
            .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
        ]),
    ]
)
