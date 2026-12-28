// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Meld",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Meld", targets: ["Meld"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "MeldCore"),
        .executableTarget(
            name: "Meld",
            dependencies: ["MeldCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "MeldCoreTests", dependencies: ["MeldCore"]),
        .testTarget(name: "MeldTests", dependencies: ["Meld", "MeldCore"]),
    ],
    swiftLanguageModes: [.v5]
)
