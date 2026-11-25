// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Orca", platforms: [.macOS(.v14)],
    products: [.executable(name: "Orca", targets: ["Orca"]), .executable(name: "orca", targets: ["OrcaCLI"]), .executable(name: "orca-bench", targets: ["OrcaBench"])],
    dependencies: [.package(path: "Packages/OrcaCore"), .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.0")],
    targets: [
        .executableTarget(name: "Orca", dependencies: ["OrcaCore"]),
        .executableTarget(name: "OrcaCLI", dependencies: ["OrcaCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
        .executableTarget(name: "OrcaBench", dependencies: ["OrcaCore"])
    ]
)
