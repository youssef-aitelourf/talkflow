// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TalkFlowCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "TalkFlowCore",
            targets: ["TalkFlowCore"]
        ),
    ],
    targets: [
        .target(
            name: "TalkFlowCore",
            resources: [
                .copy("Resources/Dictionaries"),
            ]
        ),
        .testTarget(
            name: "TalkFlowCoreTests",
            dependencies: ["TalkFlowCore"]
        ),
    ]
)
