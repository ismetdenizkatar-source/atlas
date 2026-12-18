// swift-tools-version:5.10
import PackageDescription

var targets: [Target] = [
    .target(name: "AtlasCore", path: "Sources/AtlasCore"),
    .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore"], path: "Tests/AtlasCoreTests"),
]
var products: [Product] = [
    .library(name: "AtlasCore", targets: ["AtlasCore"]),
]

#if os(macOS)
// The AppKit app is only built on macOS. AtlasCore tests also run on Linux CI.
targets.append(.executableTarget(name: "ATLAS", dependencies: ["AtlasCore"], path: "Sources/ATLAS"))
products.append(.executable(name: "ATLAS", targets: ["ATLAS"]))
#endif

let package = Package(
    name: "ATLAS",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
