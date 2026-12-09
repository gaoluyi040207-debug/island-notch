// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "IslandReplica",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "IslandReplica", targets: ["IslandReplica"]),
        .executable(name: "island-bridge", targets: ["island-bridge"]),
        .executable(name: "island-fan-helper", targets: ["island-fan-helper"]),
    ],
    targets: [
        .target(name: "IslandShared"),
        .target(name: "SMCKit", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "island-bridge", dependencies: ["IslandShared"]),
        .executableTarget(name: "island-fan-helper", dependencies: ["IslandShared", "SMCKit"]),
        .executableTarget(
            name: "IslandReplica",
            dependencies: ["IslandShared", "SMCKit"],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
    ]
)
