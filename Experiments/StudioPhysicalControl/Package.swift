// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioPhysicalControl",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .executable(name: "MeasureTilt", targets: ["MeasureTilt"])
    ],
    dependencies: [
        .package(path: "../../EchoelStudio/Core"),
        .package(path: "../../EchoelStudio/Engine")
    ],
    targets: [
        .executableTarget(name: "MeasureTilt", dependencies: [
            .product(name: "EchoelCore", package: "Core"),
            .product(name: "EchoelEngine", package: "Engine")
        ])
    ]
)
