// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EnpassCompanion",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "CompanionCore"),
        .executableTarget(name: "EnpassCompanion", dependencies: ["CompanionCore"]),
        // packed as an .appex by build-app.sh, when there is a profile to sign it with
        .executableTarget(name: "EnpassAutoFill", dependencies: ["CompanionCore"]),
        .testTarget(name: "CompanionCoreTests", dependencies: ["CompanionCore", "EnpassAutoFill"]),
    ]
)
