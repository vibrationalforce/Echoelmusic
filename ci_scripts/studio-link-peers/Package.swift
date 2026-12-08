// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LinkPeerFixture",
    dependencies: [.package(path: "../../EchoelStudio/Core")],
    targets: [.executableTarget(name: "Fixture", dependencies: [.product(name: "EchoelCore", package: "Core")],
                                path: "Fixture")])
