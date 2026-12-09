// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FrozenEvaluation",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "..")],
    targets: [.executableTarget(name: "FrozenEvaluation", dependencies: [.product(name: "EchoelCore", package: "Core")])]
)
