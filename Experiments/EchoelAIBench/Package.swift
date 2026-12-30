// swift-tools-version: 6.2
import PackageDescription

// A standalone device experiment. Neither app nor either extension depends on this package.
let apple: TargetDependencyCondition? = .when(platforms: [.iOS, .macOS])
let package = Package(
  name: "EchoelAIBench",
  platforms: [.iOS(.v18), .macOS(.v14)],
  products: [.library(name: "BenchCore", targets: ["BenchCore"])],
  dependencies: [.package(url: "https://github.com/ml-explore/mlx-swift-lm.git", exact: "2.30.3")],
  targets: [
    .target(name: "BenchCore"),
    .testTarget(
      name: "DeviceBench",
      dependencies: [
        "BenchCore",
        .product(name: "MLXLLM", package: "mlx-swift-lm", condition: apple),
        .product(name: "MLXLMCommon", package: "mlx-swift-lm", condition: apple),
      ]),
  ])
