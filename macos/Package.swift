// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BridgeyMac",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "BridgeyMac", targets: ["BridgeyMac"]),
        .executable(name: "BridgeyShareExtension", targets: ["BridgeyShareExtension"]),
    ],
    targets: [
        .target(name: "BridgeyShareCore"),
        .executableTarget(name: "BridgeyMac", dependencies: ["BridgeyShareCore"]),
        .executableTarget(name: "BridgeyShareExtension", dependencies: ["BridgeyShareCore"]),
        .testTarget(name: "BridgeyMacTests", dependencies: ["BridgeyMac", "BridgeyShareCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
