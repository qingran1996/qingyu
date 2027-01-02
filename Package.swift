// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "Island",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ClipboardRPC", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "Engine", dependencies: ["ClipboardRPC"]),
        .executableTarget(name: "Island", dependencies: ["Engine"]),
        .executableTarget(name: "IslandBench", dependencies: ["Engine"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine"]),
        .testTarget(name: "IslandTests", dependencies: ["Island", "Engine"])
    ]
)
