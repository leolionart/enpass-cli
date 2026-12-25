// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EnpassCompanion",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "CompanionCore"),
        .executableTarget(name: "EnpassCompanion", dependencies: ["CompanionCore"]),
        .testTarget(name: "CompanionCoreTests", dependencies: ["CompanionCore"]),
    ]
)
