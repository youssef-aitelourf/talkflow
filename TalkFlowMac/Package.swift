// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TalkFlowMac",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(
            name: "TalkFlowMac",
            targets: ["TalkFlowMac"]
        ),
    ],
    dependencies: [
        .package(path: "../Packages/TalkFlowCore"),
    ],
    targets: [
        .executableTarget(
            name: "TalkFlowMac",
            dependencies: [
                .product(name: "TalkFlowCore", package: "TalkFlowCore"),
            ],
            path: "Sources/TalkFlowMac"
        ),
    ]
)
