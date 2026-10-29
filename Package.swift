// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LidAwake",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LidAwakeCore", targets: ["LidAwakeCore"]),
        .executable(name: "lidawake", targets: ["lidawake"]),
        .executable(name: "LidAwakeApp", targets: ["LidAwakeApp"]),
    ],
    targets: [
        .target(name: "LidAwakeCore"),
        .executableTarget(name: "lidawake", dependencies: ["LidAwakeCore"]),
        .executableTarget(name: "LidAwakeApp", dependencies: ["LidAwakeCore"]),
        .testTarget(name: "LidAwakeCoreTests", dependencies: ["LidAwakeCore"]),
    ]
)
