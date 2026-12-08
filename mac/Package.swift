// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "qw-sender",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "qw-sender")]
)
