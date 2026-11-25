// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "CoveCore", platforms: [.macOS(.v14)], products: [.library(name: "CoveCore", targets: ["CoveCore"])], targets: [.target(name: "CoveCore"), .testTarget(name: "CoveCoreTests", dependencies: ["CoveCore"])])
