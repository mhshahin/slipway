// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Slipway",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Slipway", targets: ["Slipway"]),
        .executable(name: "SlipwayHelper", targets: ["SlipwayHelper"]),
    ],
    targets: [
        .target(name: "SlipwayKit"),
        .executableTarget(name: "Slipway", dependencies: ["SlipwayKit"]),
        .executableTarget(name: "SlipwayHelper", dependencies: ["SlipwayKit"]),
        .executableTarget(name: "slipwayctl", dependencies: ["SlipwayKit"]),
        .testTarget(name: "SlipwayKitTests", dependencies: ["SlipwayKit"]),
        .testTarget(name: "SlipwayHelperTests", dependencies: ["SlipwayHelper"]),
        .testTarget(name: "SlipwayTests", dependencies: ["Slipway"]),
    ]
)
