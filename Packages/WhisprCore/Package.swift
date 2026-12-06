// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WhisprCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "WhisprCore",
            targets: ["WhisprCore"]
        ),
    ],
    targets: [
        .target(
            name: "WhisprCore"
        ),
        .testTarget(
            name: "WhisprCoreTests",
            dependencies: ["WhisprCore"]
        ),
    ]
)
