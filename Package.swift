// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Cove", defaultLocalization: "ja", platforms: [.macOS(.v14)],
    products: [.executable(name: "Cove", targets: ["Cove"]), .executable(name: "cove-files", targets: ["CoveCLI"]), .executable(name: "cove-bench", targets: ["CoveBench"])],
    dependencies: [.package(path: "Packages/CoveCore"), .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.0")],
    targets: [
        .executableTarget(name: "Cove", dependencies: ["CoveCore"], resources: [.process("Resources"), .copy("MaterialIcons")]),
        .executableTarget(name: "CoveCLI", dependencies: ["CoveCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
        .executableTarget(name: "CoveBench", dependencies: ["CoveCore"]),
        .testTarget(name: "CoveTests", dependencies: ["Cove"])
    ]
)
