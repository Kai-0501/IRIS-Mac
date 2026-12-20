// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "IRIS",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "IRIS", targets: ["IRIS"]),
        .executable(name: "AXProbe", targets: ["AXProbe"])
    ],
    targets: [
        .target(name: "LabCore"),
        .executableTarget(name: "IRIS", dependencies: ["LabCore"]),
        .executableTarget(name: "AXProbe"),
        .testTarget(name: "IRISTests", dependencies: ["LabCore"])
    ]
)
