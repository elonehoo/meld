// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Meld",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Meld", targets: ["Meld"])],
    targets: [
        .target(name: "MeldCore"),
        .executableTarget(name: "Meld", dependencies: ["MeldCore"]),
        .testTarget(name: "MeldCoreTests", dependencies: ["MeldCore"]),
        .testTarget(name: "MeldTests", dependencies: ["Meld", "MeldCore"]),
    ],
    swiftLanguageModes: [.v5]
)
