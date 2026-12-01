// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioPhysicalControl",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PhysicalControl", targets: ["PhysicalControl"]),
        .executable(name: "MeasureTilt", targets: ["MeasureTilt"])
    ],
    dependencies: [
        .package(path: "../../EchoelStudio/Core"),
        .package(path: "../../EchoelStudio/Engine")
    ],
    targets: [
        .target(name: "PhysicalControl", dependencies: [
            .product(name: "EchoelCore", package: "Core"),
            .product(name: "EchoelEngine", package: "Engine")
        ]),
        .executableTarget(name: "MeasureTilt", dependencies: [
            "PhysicalControl",
            .product(name: "EchoelCore", package: "Core"),
            .product(name: "EchoelEngine", package: "Engine")
        ]),
        .testTarget(name: "PhysicalControlTests", dependencies: [
            "PhysicalControl",
            .product(name: "EchoelCore", package: "Core"),
            .product(name: "EchoelEngine", package: "Engine")
        ])
    ])
