// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TweakLoader",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "TweakCore", targets: ["TweakCore"]),
        .library(name: "TweakUI", targets: ["TweakUI"])
    ],
    targets: [
        .target(name: "TweakCore", resources: [.process("Resources")]),
        .target(name: "TweakUI", dependencies: ["TweakCore"], resources: [.process("Resources")]),
        .testTarget(name: "TweakCoreTests", dependencies: ["TweakCore"])
    ]
)
