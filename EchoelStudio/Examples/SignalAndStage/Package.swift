// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SignalAndStage",
    dependencies: [
        .package(path: "../EchoelBodySignals"),
        .package(path: "../EchoelStageProtocols"),
    ],
    targets: [
        .executableTarget(name: "SignalAndStage", dependencies: [
            .product(name: "EchoelBodySignals", package: "EchoelBodySignals"),
            .product(name: "EchoelStageProtocols", package: "EchoelStageProtocols"),
        ]),
    ]
)
