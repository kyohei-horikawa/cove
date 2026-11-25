// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "OrcaCore", platforms: [.macOS(.v14)], products: [.library(name: "OrcaCore", targets: ["OrcaCore"])], targets: [.target(name: "OrcaCore"), .testTarget(name: "OrcaCoreTests", dependencies: ["OrcaCore"])])
