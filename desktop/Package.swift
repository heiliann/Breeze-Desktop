// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "BreezeDesktop", platforms: [.macOS(.v14)],
    products: [.executable(name: "BreezeDesktop", targets: ["BreezeDesktop"])],
    targets: [
        .target(name: "BreezeCore"),
        .executableTarget(name: "BreezeDesktop", dependencies: ["BreezeCore"]),
        .testTarget(name: "BreezeCoreTests", dependencies: ["BreezeCore", "BreezeDesktop"])
    ], swiftLanguageModes: [.v5]
)
