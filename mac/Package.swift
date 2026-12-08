// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrchardVR",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "VirtualDisplay"),
        .executableTarget(name: "OrchardVR", dependencies: ["VirtualDisplay"]),
    ]
)
